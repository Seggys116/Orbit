//  A real TLS origin presenting a refused cert (hand-encoded X.509 since LibreSSL's
//  `req` can't set arbitrary notBefore/notAfter), deliberately self-signed and expired.
//  Served in process over Network.framework, so no interpreter is launched from the test host.

import CommonCrypto
import CryptoKit
import Foundation
import Network
import Security

final class LiveHTTPSTestServer {

    enum ServerError: Error, CustomStringConvertible {
        case keyGeneration(String)
        case signing(String)
        case identity(String)
        case listener(String)

        var description: String {
            switch self {
            case .keyGeneration(let detail): return "key generation failed: \(detail)"
            case .signing(let detail): return "certificate signing failed: \(detail)"
            case .identity(let detail): return "TLS identity could not be built: \(detail)"
            case .listener(let detail): return "TLS listener did not start: \(detail)"
            }
        }
    }

    nonisolated struct Route: Sendable {
        var contentType: String
        var body: String

        init(contentType: String = "text/html; charset=utf-8", body: String) {
            self.contentType = contentType
            self.body = body
        }
    }

    /// What the served certificate actually says, so a test asserts against
    /// these rather than against a copy of the same literals.
    struct CertificateFacts {
        var issuerCommonName: String
        var subjectCommonName: String
        var notBefore: Date
        var notAfter: Date
    }

    let port: UInt16
    let certificate: CertificateFacts

    private let listener: NWListener
    private let connections: LiveHTTPSConnections
    private var isStopped = false

    var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }

    init(
        routes: [String: Route],
        issuerCommonName: String = "Orbit Test Untrusted CA",
        subjectCommonName: String = "127.0.0.1",
        notBefore: Date = Date(timeIntervalSince1970: 1_262_304_000),  // 2010-01-01
        notAfter: Date = Date(timeIntervalSince1970: 1_293_840_000),   // 2011-01-01
        port requestedPort: UInt16? = nil,
        keepsConnectionsOpen: Bool = false
    ) throws {
        certificate = CertificateFacts(
            issuerCommonName: issuerCommonName,
            subjectCommonName: subjectCommonName,
            notBefore: notBefore,
            notAfter: notAfter
        )

        let material = try SelfSignedCertificate.make(
            issuerCommonName: issuerCommonName,
            subjectCommonName: subjectCommonName,
            notBefore: notBefore,
            notAfter: notAfter
        )
        let identity = try InMemoryIdentity.make(
            certificateDER: material.certificateDER, privateKeyPKCS1: material.privateKeyPKCS1
        )
        guard let secIdentity = sec_identity_create(identity) else {
            throw ServerError.identity("sec_identity_create returned nil")
        }

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: requestedPort.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        parameters.allowLocalEndpointReuse = requestedPort != nil

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw ServerError.listener(String(describing: error))
        }
        let queue = DispatchQueue(label: "OrbitAppTests.LiveHTTPSTestServer")
        let connections = LiveHTTPSConnections(routes: routes, queue: queue, keepsOpen: keepsConnectionsOpen)
        listener.newConnectionHandler = { connection in connections.serve(connection) }
        self.listener = listener
        self.connections = connections
        port = try Self.start(listener, on: queue)
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        listener.cancel()
        connections.cancelAll()
    }

    deinit { stop() }

    // MARK: - Listening

    /// the kernel picks the port, so no window exists for another process to take one chosen here first.
    private static func start(_ listener: NWListener, on queue: DispatchQueue) throws -> UInt16 {
        let outcome = ListenerOutcome()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.settle(listener.port.map { .success($0.rawValue) } ?? .failure(ServerError.listener("ready with no port")))
            case .failed(let error), .waiting(let error):
                outcome.settle(.failure(ServerError.listener(String(describing: error))))
            case .cancelled:
                outcome.settle(.failure(ServerError.listener("cancelled before it was ready")))
            default:
                break
            }
        }
        listener.start(queue: queue)
        guard let result = outcome.wait(timeout: .now() + 30) else {
            listener.cancel()
            throw ServerError.listener("no ready or failed state within 30 s")
        }
        if case .failure = result { listener.cancel() }
        return try result.get()
    }
}

/// the first state the listener settles into; later states are ignored.
nonisolated private final class ListenerOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private let settled = DispatchSemaphore(value: 0)
    private var result: Result<UInt16, Error>?

    func settle(_ value: Result<UInt16, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard result == nil else { return }
        result = value
        settled.signal()
    }

    func wait(timeout: DispatchTime) -> Result<UInt16, Error>? {
        guard settled.wait(timeout: timeout) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

/// answers one HTTP/1.1 request per connection, then closes it, as `Connection: close` promises, unless told to keep it open.
nonisolated private final class LiveHTTPSConnections: @unchecked Sendable {
    private let routes: [String: LiveHTTPSTestServer.Route]
    private let queue: DispatchQueue
    private let keepsOpen: Bool
    private let lock = NSLock()
    private var open: [ObjectIdentifier: NWConnection] = [:]
    private var isCancelled = false

    init(routes: [String: LiveHTTPSTestServer.Route], queue: DispatchQueue, keepsOpen: Bool) {
        self.routes = routes
        self.keepsOpen = keepsOpen
        self.queue = queue
    }

    func serve(_ connection: NWConnection) {
        lock.lock()
        let accepted = !isCancelled
        if accepted { open[ObjectIdentifier(connection)] = connection }
        lock.unlock()
        guard accepted else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.forget(connection)
            default: break
            }
        }
        connection.start(queue: queue)
        receiveHead(on: connection, buffered: Data())
    }

    func cancelAll() {
        lock.lock()
        isCancelled = true
        let all = Array(open.values)
        open.removeAll()
        lock.unlock()
        all.forEach { $0.cancel() }
    }

    private func forget(_ connection: NWConnection) {
        lock.lock()
        open.removeValue(forKey: ObjectIdentifier(connection))
        lock.unlock()
    }

    private func receiveHead(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffered
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(on: connection, head: buffer[..<end.lowerBound])
                if self.keepsOpen { self.receiveHead(on: connection, buffered: Data(buffer[end.upperBound...])) }
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveHead(on: connection, buffered: buffer)
            }
        }
    }

    private func respond(on connection: NWConnection, head: Data) {
        let requestLine = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target

        var response: String
        var body = Data()
        if let route = routes[path] {
            body = Data(route.body.utf8)
            response = "HTTP/1.1 200 OK\r\n"
            response += "Content-Type: \(route.contentType)\r\n"
            response += "Content-Length: \(body.count)\r\n"
            response += "Access-Control-Allow-Origin: *\r\n"
        } else {
            response = "HTTP/1.1 404 Not Found\r\n"
            response += "Content-Length: 0\r\n"
        }
        response += "Connection: \(keepsOpen ? "keep-alive" : "close")\r\n\r\n"
        var payload = Data(response.utf8)
        payload.append(body)
        if keepsOpen {
            connection.send(content: payload, completion: .contentProcessed { _ in })
            return
        }
        connection.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

// MARK: - In-memory identity

/// a SecIdentity needs its certificate and key paired by Security. SecPKCS12Import with kSecImportToMemoryOnly
/// does that without touching any keychain, so the pair is wrapped in a PKCS #12 blob (RFC 7292) built here.
nonisolated enum InMemoryIdentity {
    private static let passphrase = "orbit-live-https"

    static func make(certificateDER: Data, privateKeyPKCS1: Data) throws -> SecIdentity {
        let localKeyID = Data(SHA256.hash(data: certificateDER).prefix(20))
        let bagAttributes = MinimalDER.set([
            MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 1, 9, 21]), MinimalDER.set([MinimalDER.octetString(localKeyID)])]),
        ])
        let privateKeyInfo = MinimalDER.sequence([
            MinimalDER.integer(0),
            MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 1, 1, 1]), MinimalDER.null]),
            MinimalDER.octetString(privateKeyPKCS1),
        ])
        // Security skips a plain keyBag, so the key travels shrouded, as OpenSSL exports it: PBES2 with AES-256-CBC.
        let keyBag = MinimalDER.sequence([
            MinimalDER.oid([1, 2, 840, 113549, 1, 12, 10, 1, 2]),
            MinimalDER.explicit(0, try shrouded(privateKeyInfo)),
            bagAttributes,
        ])
        let certBag = MinimalDER.sequence([
            MinimalDER.oid([1, 2, 840, 113549, 1, 12, 10, 1, 3]),
            MinimalDER.explicit(0, MinimalDER.sequence([
                MinimalDER.oid([1, 2, 840, 113549, 1, 9, 22, 1]), MinimalDER.explicit(0, MinimalDER.octetString(certificateDER)),
            ])),
            bagAttributes,
        ])
        let authenticatedSafe = MinimalDER.sequence([
            dataContentInfo(MinimalDER.sequence([certBag])),
            dataContentInfo(MinimalDER.sequence([keyBag])),
        ])

        let salt = randomBytes(16)
        let iterations = 2048
        let macKey = derivedKey(salt: salt, iterations: iterations, purpose: 3, length: SHA256.byteCount)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: authenticatedSafe, using: SymmetricKey(data: macKey)))
        let macData = MinimalDER.sequence([
            MinimalDER.sequence([
                MinimalDER.sequence([MinimalDER.oid([2, 16, 840, 1, 101, 3, 4, 2, 1]), MinimalDER.null]),
                MinimalDER.octetString(mac),
            ]),
            MinimalDER.octetString(salt),
            MinimalDER.integer(iterations),
        ])
        let pfx = MinimalDER.sequence([MinimalDER.integer(3), dataContentInfo(authenticatedSafe), macData])

        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: true,
        ]
        var items: CFArray?
        let status = SecPKCS12Import(pfx as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw LiveHTTPSTestServer.ServerError.identity("SecPKCS12Import: \(message)")
        }
        guard let entry = (items as? [[String: Any]])?.first,
              let value = entry[kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID()
        else {
            throw LiveHTTPSTestServer.ServerError.identity("SecPKCS12Import returned no identity")
        }
        return value as! SecIdentity
    }

    /// EncryptedPrivateKeyInfo under PBES2 (RFC 8018): PBKDF2 with HMAC-SHA256, then AES-256-CBC.
    private static func shrouded(_ privateKeyInfo: Data) throws -> Data {
        let salt = randomBytes(16)
        let iv = randomBytes(kCCBlockSizeAES128)
        let iterations = 2048
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES256)
        let password = Array(passphrase.utf8)
        let derived = password.withUnsafeBufferPointer { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, passwordBytes.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                    &key, key.count
                )
            }
        }
        guard derived == kCCSuccess else {
            throw LiveHTTPSTestServer.ServerError.identity("PBKDF2 failed: \(derived)")
        }
        var ciphertext = [UInt8](repeating: 0, count: privateKeyInfo.count + kCCBlockSizeAES128)
        var written = 0
        let status = privateKeyInfo.withUnsafeBytes { plain in
            iv.withUnsafeBytes { ivBytes in
                CCCrypt(
                    CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, ivBytes.baseAddress,
                    plain.baseAddress, plain.count,
                    &ciphertext, ciphertext.count, &written
                )
            }
        }
        guard status == kCCSuccess else {
            throw LiveHTTPSTestServer.ServerError.identity("AES-256-CBC failed: \(status)")
        }
        let algorithm = MinimalDER.sequence([
            MinimalDER.oid([1, 2, 840, 113549, 1, 5, 13]),
            MinimalDER.sequence([
                MinimalDER.sequence([
                    MinimalDER.oid([1, 2, 840, 113549, 1, 5, 12]),
                    MinimalDER.sequence([
                        MinimalDER.octetString(salt),
                        MinimalDER.integer(iterations),
                        MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 2, 9]), MinimalDER.null]),
                    ]),
                ]),
                MinimalDER.sequence([MinimalDER.oid([2, 16, 840, 1, 101, 3, 4, 1, 42]), MinimalDER.octetString(iv)]),
            ]),
        ])
        return MinimalDER.sequence([algorithm, MinimalDER.octetString(Data(ciphertext.prefix(written)))])
    }

    private static func randomBytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private static func dataContentInfo(_ content: Data) -> Data {
        MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 1, 7, 1]), MinimalDER.explicit(0, MinimalDER.octetString(content))])
    }

    /// RFC 7292 appendix B.2 with SHA-256; purpose 3 derives the MAC key.
    private static func derivedKey(salt: Data, iterations: Int, purpose: UInt8, length: Int) -> Data {
        let blockSize = 64
        var password: [UInt8] = []
        for unit in passphrase.utf16 { password += [UInt8(unit >> 8), UInt8(unit & 0xFF)] }
        password += [0, 0]
        func filled(_ bytes: [UInt8]) -> [UInt8] {
            guard !bytes.isEmpty else { return [] }
            let count = blockSize * ((bytes.count + blockSize - 1) / blockSize)
            return (0..<count).map { bytes[$0 % bytes.count] }
        }
        let diversifier = [UInt8](repeating: purpose, count: blockSize)
        var input = filled(Array(salt)) + filled(password)
        var output: [UInt8] = []
        while output.count < length {
            var block = Array(SHA256.hash(data: diversifier + input))
            for _ in 1..<iterations { block = Array(SHA256.hash(data: block)) }
            output += block
            guard output.count < length else { break }
            let addend = (0..<blockSize).map { block[$0 % block.count] }
            for start in stride(from: 0, to: input.count, by: blockSize) {
                var carry = 1
                for index in stride(from: blockSize - 1, through: 0, by: -1) {
                    let sum = Int(input[start + index]) + Int(addend[index]) + carry
                    input[start + index] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
            }
        }
        return Data(output.prefix(length))
    }
}

// MARK: - Certificate generation

nonisolated enum SelfSignedCertificate {

    struct Material {
        var certificateDER: Data
        var privateKeyPKCS1: Data
    }

    static func make(
        issuerCommonName: String,
        subjectCommonName: String,
        notBefore: Date,
        notAfter: Date
    ) throws -> Material {
        var error: Unmanaged<CFError>?
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            // Never a keychain item: a test must not leave key material behind.
            // The identity built from it is imported in memory only.
            kSecAttrIsPermanent as String: false,
        ]
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw LiveHTTPSTestServer.ServerError.keyGeneration(String(describing: error?.takeRetainedValue()))
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw LiveHTTPSTestServer.ServerError.keyGeneration("SecKeyCopyPublicKey returned nil")
        }
        guard let pkcs1PublicKey = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw LiveHTTPSTestServer.ServerError.keyGeneration(String(describing: error?.takeRetainedValue()))
        }
        guard let pkcs1PrivateKey = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            throw LiveHTTPSTestServer.ServerError.keyGeneration(String(describing: error?.takeRetainedValue()))
        }

        let signatureAlgorithm = MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 1, 1, 11]), MinimalDER.null])
        let subjectPublicKeyInfo = MinimalDER.sequence([
            MinimalDER.sequence([MinimalDER.oid([1, 2, 840, 113549, 1, 1, 1]), MinimalDER.null]),
            MinimalDER.bitString(pkcs1PublicKey),
        ])

        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[0] &= 0x7F
        serial[0] |= 0x01

        let tbs = MinimalDER.sequence([
            MinimalDER.explicit(0, MinimalDER.integer(2)),
            MinimalDER.integer(serial),
            signatureAlgorithm,
            name(commonName: issuerCommonName),
            MinimalDER.sequence([MinimalDER.utcTime(notBefore), MinimalDER.utcTime(notAfter)]),
            name(commonName: subjectCommonName),
            subjectPublicKeyInfo,
            MinimalDER.explicit(3, MinimalDER.sequence(extensions(subjectCommonName: subjectCommonName))),
        ])

        guard let signature = SecKeyCreateSignature(
            privateKey, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &error
        ) as Data? else {
            throw LiveHTTPSTestServer.ServerError.signing(String(describing: error?.takeRetainedValue()))
        }

        let certificate = MinimalDER.sequence([tbs, signatureAlgorithm, MinimalDER.bitString(signature)])
        return Material(certificateDER: certificate, privateKeyPKCS1: pkcs1PrivateKey)
    }

    private static func name(commonName: String) -> Data {
        MinimalDER.sequence([MinimalDER.set([MinimalDER.sequence([MinimalDER.oid([2, 5, 4, 3]), MinimalDER.utf8String(commonName)])])])
    }

    // subjectAltName is not optional, or Chromium rejects the certificate for
    // the name and the error under test changes.
    private static func extensions(subjectCommonName: String) -> [Data] {
        var result: [Data] = [
            extensionEntry(oid: [2, 5, 29, 19], critical: true, value: MinimalDER.sequence([])),
            extensionEntry(
                oid: [2, 5, 29, 15], critical: true,
                // digitalSignature + keyEncipherment, 6 unused bits.
                value: Data([0x03, 0x02, 0x05, 0xA0])
            ),
            extensionEntry(
                oid: [2, 5, 29, 37], critical: false,
                value: MinimalDER.sequence([MinimalDER.oid([1, 3, 6, 1, 5, 5, 7, 3, 1])])
            ),
        ]
        if let octets = ipv4Octets(subjectCommonName) {
            result.append(
                extensionEntry(
                    oid: [2, 5, 29, 17], critical: false,
                    // GeneralNames { iPAddress [7] IMPLICIT OCTET STRING }
                    value: MinimalDER.sequence([MinimalDER.tlv(0x87, Data(octets))])
                )
            )
        } else {
            result.append(
                extensionEntry(
                    oid: [2, 5, 29, 17], critical: false,
                    // GeneralNames { dNSName [2] IMPLICIT IA5String }
                    value: MinimalDER.sequence([MinimalDER.tlv(0x82, Data(subjectCommonName.utf8))])
                )
            )
        }
        return result
    }

    private static func extensionEntry(oid: [UInt], critical: Bool, value: Data) -> Data {
        var parts = [MinimalDER.oid(oid)]
        if critical { parts.append(MinimalDER.boolean(true)) }
        parts.append(MinimalDER.octetString(value))
        return MinimalDER.sequence(parts)
    }

    private static func ipv4Octets(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { UInt8($0) }
        return octets.count == 4 ? octets : nil
    }
}

// MARK: - Minimal DER encoder

nonisolated enum MinimalDER {

    static let null = Data([0x05, 0x00])

    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        out.append(length(content.count))
        out.append(content)
        return out
    }

    static func sequence(_ parts: [Data]) -> Data { tlv(0x30, parts.reduce(into: Data()) { $0.append($1) }) }

    static func set(_ parts: [Data]) -> Data { tlv(0x31, parts.reduce(into: Data()) { $0.append($1) }) }

    static func explicit(_ tagNumber: UInt8, _ content: Data) -> Data { tlv(0xA0 | tagNumber, content) }

    static func integer(_ value: Int) -> Data {
        var bytes: [UInt8] = []
        var remaining = value
        repeat {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        } while remaining != 0
        if let first = bytes.first, first >= 0x80 { bytes.insert(0, at: 0) }
        return tlv(0x02, Data(bytes))
    }

    static func integer(_ value: Data) -> Data {
        var bytes = Array(value)
        while bytes.count > 1, bytes[0] == 0, bytes[1] < 0x80 { bytes.removeFirst() }
        if let first = bytes.first, first >= 0x80 { bytes.insert(0, at: 0) }
        return tlv(0x02, Data(bytes))
    }

    static func bitString(_ content: Data) -> Data {
        var payload = Data([0])
        payload.append(content)
        return tlv(0x03, payload)
    }

    static func octetString(_ content: Data) -> Data { tlv(0x04, content) }

    static func boolean(_ value: Bool) -> Data { Data([0x01, 0x01, value ? 0xFF : 0x00]) }

    static func utf8String(_ value: String) -> Data { tlv(0x0C, Data(value.utf8)) }

    static func oid(_ components: [UInt]) -> Data {
        guard components.count >= 2 else { return tlv(0x06, Data()) }
        var bytes: [UInt8] = [UInt8(components[0] * 40 + components[1])]
        for component in components.dropFirst(2) {
            var group: [UInt8] = [UInt8(component & 0x7F)]
            var remaining = component >> 7
            while remaining > 0 {
                group.insert(UInt8((remaining & 0x7F) | 0x80), at: 0)
                remaining >>= 7
            }
            bytes.append(contentsOf: group)
        }
        return tlv(0x06, Data(bytes))
    }

    // UTCTime, not GeneralizedTime: RFC 5280 requires it for any date before
    // 2050, which every date this file produces is.
    static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(formatter.string(from: date).utf8))
    }

    private static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var remaining = count
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}
