import Foundation
import XCTest

final class CertificateExceptionStoreTests: XCTestCase {

    private let router = Data("router certificate".utf8)
    private let impostor = Data("another certificate".utf8)
    private let host = "192.168.1.1"

    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("certificate-exceptions.json", isDirectory: false) }

    override func setUp() async throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("CertificateExceptionStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func approve(_ certificate: Data, in store: CertificateExceptionStore, host: String? = nil, port: Int = 443, profile: String = "work") {
        store.approve(certificateDER: certificate, subject: "Router", host: host ?? self.host, port: port, profile: profile)
    }

    private func isApproved(_ certificate: Data, in store: CertificateExceptionStore, host: String? = nil, port: Int = 443, profile: String = "work") -> Bool {
        store.isApproved(certificateDER: certificate, host: host ?? self.host, port: port, profile: profile)
    }

    // MARK: - Certificates

    func testOnlyTheApprovedCertificateIsAccepted() {
        let store = CertificateExceptionStore(fileURL: nil)
        XCTAssertFalse(isApproved(router, in: store))
        approve(router, in: store)
        XCTAssertTrue(isApproved(router, in: store))
        XCTAssertFalse(isApproved(impostor, in: store))
    }

    func testHostPortAndProfileAreSeparate() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store)
        XCTAssertFalse(isApproved(router, in: store, host: "192.168.1.2"))
        XCTAssertFalse(isApproved(router, in: store, port: 8443))
        XCTAssertFalse(isApproved(router, in: store, profile: "home"))
    }

    func testTheSameHostWrittenDifferentlyIsOneHost() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store, host: "Router.Local.")
        XCTAssertTrue(isApproved(router, in: store, host: "router.local"))
        approve(router, in: store, host: "[FE80::1]")
        XCTAssertTrue(isApproved(router, in: store, host: "fe80::1"))
    }

    func testAChangedCertificateIsReportedAgainstTheApprovedOne() {
        let store = CertificateExceptionStore(fileURL: nil)
        XCTAssertNil(store.previouslyApprovedDifferent(certificateDER: impostor, host: host, port: 443, profile: "work"))
        approve(router, in: store)
        XCTAssertNil(store.previouslyApprovedDifferent(certificateDER: router, host: host, port: 443, profile: "work"))
        let previous = store.previouslyApprovedDifferent(certificateDER: impostor, host: host, port: 443, profile: "work")
        XCTAssertEqual(previous?.fingerprint, CertificateExceptionStore.fingerprint(of: router))
        XCTAssertEqual(previous?.subject, "Router")
    }

    func testTheFingerprintIsSHA256() {
        XCTAssertEqual(
            CertificateExceptionStore.fingerprint(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    // MARK: - Outdated encryption

    func testApprovingACertificateDoesNotApproveOutdatedEncryption() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store)
        XCTAssertFalse(store.isOutdatedEncryptionApproved(host: host, port: 443, profile: "work"))
    }

    func testApprovingOutdatedEncryptionDoesNotApproveACertificate() {
        let store = CertificateExceptionStore(fileURL: nil)
        store.approveOutdatedEncryption(host: host, port: 443, profile: "work")
        XCTAssertTrue(store.isOutdatedEncryptionApproved(host: host, port: 443, profile: "work"))
        XCTAssertFalse(isApproved(router, in: store))
        XCTAssertNil(
            store.previouslyApprovedDifferent(certificateDER: router, host: host, port: 443, profile: "work"),
            "no certificate was approved, so none can have changed"
        )
        XCTAssertFalse(store.isOutdatedEncryptionApproved(host: host, port: 8443, profile: "work"))
        XCTAssertFalse(store.isOutdatedEncryptionApproved(host: host, port: 443, profile: "home"))
    }

    // MARK: - Removal

    func testRemovingForgetsBothKindsForThatHostOnly() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store)
        store.approveOutdatedEncryption(host: host, port: 443, profile: "work")
        approve(router, in: store, host: "other.test")
        store.remove(host: host, port: 443, profile: "work")
        XCTAssertTrue(store.exceptions(host: host, port: 443, profile: "work").isEmpty)
        XCTAssertFalse(isApproved(router, in: store))
        XCTAssertFalse(store.isOutdatedEncryptionApproved(host: host, port: 443, profile: "work"))
        XCTAssertTrue(isApproved(router, in: store, host: "other.test"))
    }

    func testRemovingAProfileLeavesTheOthers() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store)
        store.approveOutdatedEncryption(host: host, port: 443, profile: "work")
        approve(router, in: store, profile: "home")
        store.removeAll(profile: "work")
        XCTAssertTrue(store.exceptions(host: host, port: 443, profile: "work").isEmpty)
        XCTAssertTrue(isApproved(router, in: store, profile: "home"))
        store.removeAll()
        XCTAssertFalse(isApproved(router, in: store, profile: "home"))
    }

    // MARK: - Security state

    func testAPageThatOnlyLoadsThroughAnExceptionIsNotSecure() {
        let store = CertificateExceptionStore(fileURL: nil)
        let url = URL(string: "https://192.168.1.1/admin")!
        XCTAssertFalse(store.isNotSecure(url: url, certificateDER: router, profile: "work"))
        approve(router, in: store)
        XCTAssertTrue(store.isNotSecure(url: url, certificateDER: router, profile: "work"))
        XCTAssertTrue(store.isNotSecure(url: url, certificateDER: nil, profile: "work"), "a load in progress must not flash as secure")
        XCTAssertFalse(store.isNotSecure(url: url, certificateDER: impostor, profile: "work"), "a page on a certificate the system trusts is secure")
        XCTAssertFalse(store.isNotSecure(url: URL(string: "https://192.168.1.1:8443/")!, certificateDER: router, profile: "work"))
        store.remove(host: host, port: 443, profile: "work")
        XCTAssertTrue(store.isNotSecure(url: url, certificateDER: router, profile: "work"), "the page on screen did not become secure by losing its approval")
    }

    func testAPageOverOutdatedEncryptionIsNotSecureWhateverItsCertificate() {
        let store = CertificateExceptionStore(fileURL: nil)
        store.approveOutdatedEncryption(host: host, port: 443, profile: "work")
        XCTAssertTrue(store.isNotSecure(url: URL(string: "https://192.168.1.1/")!, certificateDER: router, profile: "work"))
    }

    // MARK: - Persistence

    func testApprovalsSurviveANewStoreOnTheSameFile() {
        let first = CertificateExceptionStore(fileURL: file)
        approve(router, in: first)
        first.approveOutdatedEncryption(host: "old.test", port: 443, profile: "work")
        first.flush()

        let second = CertificateExceptionStore(fileURL: file)
        XCTAssertTrue(isApproved(router, in: second))
        XCTAssertFalse(isApproved(impostor, in: second))
        XCTAssertTrue(second.isOutdatedEncryptionApproved(host: "old.test", port: 443, profile: "work"))
        XCTAssertFalse(second.isOutdatedEncryptionApproved(host: host, port: 443, profile: "work"))

        second.removeAll()
        second.flush()
        XCTAssertFalse(isApproved(router, in: CertificateExceptionStore(fileURL: file)))
    }

    func testAnEphemeralStoreKeepsNothingForTheNextOne() {
        let store = CertificateExceptionStore(fileURL: nil)
        approve(router, in: store)
        store.flush()
        XCTAssertFalse(isApproved(router, in: CertificateExceptionStore(fileURL: nil)))
    }

    func testEphemeralApprovalsNeverReachTheSharedStoreOrItsFile() {
        let profile = UUID().uuidString
        approve(router, in: .store(persistent: false), profile: profile)
        CertificateExceptionStore.ephemeral.flush()
        CertificateExceptionStore.shared.flush()
        XCTAssertFalse(isApproved(router, in: .shared, profile: profile))
        let written = (try? String(contentsOf: CertificateExceptionStore.defaultFileURL, encoding: .utf8)) ?? ""
        XCTAssertFalse(written.contains(profile))
        CertificateExceptionStore.ephemeral.removeAll(profile: profile)
    }

    func testAnUnreadableFileMeansNoExceptionsAndCanBeReplaced() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: file)
        let store = CertificateExceptionStore(fileURL: file)
        XCTAssertFalse(isApproved(router, in: store))
        approve(router, in: store)
        store.flush()
        XCTAssertTrue(isApproved(router, in: CertificateExceptionStore(fileURL: file)))
    }

    func testConcurrentUseLosesNothing() async {
        let store = CertificateExceptionStore(fileURL: file)
        let certificate = router
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    store.approve(certificateDER: certificate, subject: "", host: "host-\(index).test", port: 443, profile: "work")
                    _ = store.isApproved(certificateDER: certificate, host: "host-\(index / 2).test", port: 443, profile: "work")
                }
            }
        }
        store.flush()
        let reopened = CertificateExceptionStore(fileURL: file)
        for index in 0..<200 {
            XCTAssertTrue(isApproved(router, in: reopened, host: "host-\(index).test"), "host-\(index).test was lost")
        }
    }
}
