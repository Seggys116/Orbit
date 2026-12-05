import ActivityKit
import Foundation
import UniformTypeIdentifiers

// compiled into both the app and the widget extension, so it may only use what both can see.
nonisolated struct DownloadActivityAttributes: ActivityAttributes {
    nonisolated enum Phase: String, Codable, Hashable, Sendable {
        case downloading
        case completed
        case failed
        case cancelled
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        // nil while the server has not said how big the file is.
        var fraction: Double?
        var bytesWritten: Int64
        var expectedBytes: Int64
        var state: Phase
    }

    var filename: String
    var host: String

    static let downloadsURL = URL(string: "orbit://downloads")!
}

extension DownloadActivityAttributes.ContentState {
    var percentText: String? {
        guard let fraction else { return nil }
        return "\(Int((min(max(fraction, 0), 1) * 100).rounded(.down)))%"
    }

    var sizeText: String {
        DownloadFormatting.progress(written: bytesWritten, expected: expectedBytes)
    }
}

nonisolated enum DownloadFormatting {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(count, 0), countStyle: .file)
    }

    static func progress(written: Int64, expected: Int64) -> String {
        guard expected > 0 else { return bytes(written) }
        return "\(bytes(written)) of \(bytes(expected))"
    }

    static func symbol(forFileName name: String, mimeType: String = "") -> String {
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
            ?? (mimeType.isEmpty ? nil : UTType(mimeType: mimeType))
        guard let type else { return "doc" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .text) { return "doc.text" }
        if type.conforms(to: .font) { return "textformat" }
        if type.conforms(to: .calendarEvent) { return "calendar" }
        if type.conforms(to: .contact) { return "person.crop.rectangle" }
        return "doc"
    }
}
