import SwiftUI
import UniformTypeIdentifiers

/// A document-based wrapper around a markdown file's text, readable and
/// writable.
///
/// Decoding is intentionally tolerant: it prefers strict UTF-8 but falls back
/// to a lossy decode so opening a file with odd bytes never fails.
struct MarkdownDocument: FileDocument {

    /// Types this document can read. Markdown UTType when available, plus
    /// plain text so `.md`, `.markdown`, `.txt`, etc. all open.
    static var readableContentTypes: [UTType] {
        var types: [UTType] = []
        if let markdown = UTType("net.daringfireball.markdown") {
            types.append(markdown)
        }
        types.append(.plainText)
        // Some files declare only the generic text type.
        types.append(.text)
        return types
    }

    /// Types this document can write back. Same set we read.
    static var writableContentTypes: [UTType] { readableContentTypes }

    /// The full markdown source text.
    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        let data = configuration.file.regularFileContents ?? Data()
        self.text = Self.decode(data)
    }

    /// Decode file bytes to text: strict UTF-8 first, falling back to a lossy
    /// decode so odd byte sequences never throw. Shared with
    /// `FileChangeMonitor` so a file re-read from an external-change watch
    /// decodes identically to the initial `FileDocument` load — otherwise the
    /// same on-disk bytes could compare unequal to what's in memory purely
    /// from a decoding difference, corrupting the clean/dirty judgement in
    /// `classifyExternalChange`.
    static func decode(_ data: Data) -> String {
        if let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Serializes `text` back out as UTF-8 for saving. Used both by explicit
    /// saves and by `DocumentGroup` when writing the document to disk.
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = Data(text.utf8)
        return FileWrapper(regularFileWithContents: data)
    }
}
