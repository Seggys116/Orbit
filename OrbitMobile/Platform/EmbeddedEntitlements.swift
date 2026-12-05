import Foundation
import MachO

// reads the entitlements the running executable was signed with; ios has no SecTaskCopyValueForEntitlement.
nonisolated enum EmbeddedEntitlements {
    private static let cached: [String: Any] = load()

    static func current() -> [String: Any] { cached }

    private static func load() -> [String: Any] {
        if let section = simulatorSection(), let plist = decode(section) {
            return plist
        }
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let blob = signatureEntitlements(in: data) else {
            return [:]
        }
        return decode(blob) ?? [:]
    }

    // simulator builds carry the entitlements in __TEXT,__entitlements because the host signature is ad hoc.
    private static func simulatorSection() -> Data? {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var size: UInt = 0
        let raw = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(raw, "__TEXT", "__entitlements", &size), size > 0 else { return nil }
        return Data(bytes: bytes, count: Int(size))
    }

    private static func decode(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func signatureEntitlements(in file: Data) -> Data? {
        guard let slice = thinSlice(in: file), slice.count >= MemoryLayout<mach_header_64>.size else { return nil }
        let magic: UInt32 = slice.readLE(at: 0)
        guard magic == MH_MAGIC_64 else { return nil }
        let commandCount: UInt32 = slice.readLE(at: 16)
        var offset = MemoryLayout<mach_header_64>.size
        for _ in 0..<commandCount {
            guard offset + 8 <= slice.count else { return nil }
            let command: UInt32 = slice.readLE(at: offset)
            let commandSize: UInt32 = slice.readLE(at: offset + 4)
            if command == UInt32(LC_CODE_SIGNATURE) {
                guard offset + 16 <= slice.count else { return nil }
                let dataOffset = Int(slice.readLE(at: offset + 8) as UInt32)
                let dataSize = Int(slice.readLE(at: offset + 12) as UInt32)
                guard dataOffset + dataSize <= slice.count else { return nil }
                return entitlementsBlob(in: slice.subdata(in: dataOffset..<(dataOffset + dataSize)))
            }
            guard commandSize > 0 else { return nil }
            offset += Int(commandSize)
        }
        return nil
    }

    private static func thinSlice(in file: Data) -> Data? {
        guard file.count >= 8 else { return nil }
        let fatMagic: UInt32 = file.readBE(at: 0)
        guard fatMagic == FAT_MAGIC else { return file }
        let count: UInt32 = file.readBE(at: 4)
        for index in 0..<Int(count) {
            let entry = 8 + index * 20
            guard entry + 20 <= file.count else { return nil }
            let cpu: UInt32 = file.readBE(at: entry)
            guard cpu == UInt32(bitPattern: CPU_TYPE_ARM64) else { continue }
            let sliceOffset = Int(file.readBE(at: entry + 8) as UInt32)
            let sliceSize = Int(file.readBE(at: entry + 12) as UInt32)
            guard sliceOffset + sliceSize <= file.count else { return nil }
            return file.subdata(in: sliceOffset..<(sliceOffset + sliceSize))
        }
        return nil
    }

    // code signature blobs are big-endian; 0xfade0cc0 is the embedded signature superblob, 0xfade7171 the xml entitlements.
    private static func entitlementsBlob(in signature: Data) -> Data? {
        guard signature.count >= 12, signature.readBE(at: 0) as UInt32 == 0xFADE0CC0 else { return nil }
        let count: UInt32 = signature.readBE(at: 8)
        for index in 0..<Int(count) {
            let entry = 12 + index * 8
            guard entry + 8 <= signature.count else { return nil }
            let blobOffset = Int(signature.readBE(at: entry + 4) as UInt32)
            guard blobOffset + 8 <= signature.count else { continue }
            guard signature.readBE(at: blobOffset) as UInt32 == 0xFADE7171 else { continue }
            let length = Int(signature.readBE(at: blobOffset + 4) as UInt32)
            guard length >= 8, blobOffset + length <= signature.count else { return nil }
            return signature.subdata(in: (blobOffset + 8)..<(blobOffset + length))
        }
        return nil
    }
}

nonisolated private extension Data {
    func readLE<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        _ = Swift.withUnsafeMutableBytes(of: &value) { copyBytes(to: $0, from: (startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size)) }
        return T(littleEndian: value)
    }

    func readBE<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        _ = Swift.withUnsafeMutableBytes(of: &value) { copyBytes(to: $0, from: (startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size)) }
        return T(bigEndian: value)
    }
}
