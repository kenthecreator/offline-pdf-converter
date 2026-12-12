import UniformTypeIdentifiers
import AppKit
import PDFKit
import CryptoKit

struct Draft: Codable {
    let source: URL
    let name: String?
    let page: Int
    let pdf: Data
    let marks: [String: MarkStyle]

    static func folder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("PDF Workset/Drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let legacy = base.appendingPathComponent("Offline PDF Converter/Drafts", isDirectory: true)
        if let drafts = try? FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil) {
            for draft in drafts where draft.pathExtension == "opcdraft" {
                let dest = folder.appendingPathComponent(draft.deletingPathExtension().lastPathComponent + ".pwdraft")
                if !FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.copyItem(at: draft, to: dest)
                }
            }
        }
        return folder
    }
}

extension Editor {
    func storeDraft(in folder: URL) throws {
        guard let source, let document, canEdit, !document.isEncrypted else { throw CocoaError(.fileWriteNoPermission) }
        let hash = SHA256.hash(data: Data(source.standardizedFileURL.path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        let target = folder.appendingPathComponent(String(source.deletingPathExtension().lastPathComponent.prefix(45)) + "-" + hash + ".pwdraft")
        var styles = [String: MarkStyle]()
        var originals = [(Markup, String?)]()
        defer { for (mark, author) in originals { mark.userName = author } }
        for i in 0..<document.pageCount {
            for case let mark as Markup in document.page(at: i)?.annotations ?? [] {
                let key = UUID().uuidString
                originals.append((mark, mark.userName))
                mark.userName = key
                styles[key] = mark.style
            }
        }
        guard let data = Markup.rendering((0..<document.pageCount).compactMap { document.page(at: $0) }, { document.dataRepresentation() }) else { throw CocoaError(.fileWriteUnknown) }
        let draft = Draft(source: source, name: suggestedName, page: index, pdf: data, marks: styles)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(draft).write(to: target, options: .atomic)
        draftRevision = revision
        update()
    }

    @discardableResult @objc func saveDraft() -> Bool {
        do { try storeDraft(in: Draft.folder()); return true }
        catch { self.error("作業を保存できませんでした。\n" + error.localizedDescription); return false }
    }

    func restoreDraft(_ url: URL) throws {
        let draft = try PropertyListDecoder().decode(Draft.self, from: Data(contentsOf: url))
        guard let input = PDFDocument(data: draft.pdf), input.pageCount > 0, !input.isEncrypted,
              draft.source.isFileURL else { throw CocoaError(.fileReadCorruptFile) }
        var styles = draft.marks
        var identifiers = Set<ObjectIdentifier>()
        for i in 0..<input.pageCount {
            guard let page = input.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
            for stamp in page.annotations {
                guard let key = stamp.userName, let style = styles.removeValue(forKey: key) else { continue }
                let mark = Markup(bounds: stamp.bounds, forType: .stamp, withProperties: nil)
                mark.live = true
                mark.style = style
                mark.contents = style.text
                mark.shouldPrint = true
                page.removeAnnotation(stamp)
                page.addAnnotation(mark)
                identifiers.insert(ObjectIdentifier(mark))
            }
        }
        guard styles.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        install(input, from: draft.source)
        suggestedName = draft.name
        pdf.marks = identifiers
        draftRevision = revision
        refresh(min(max(0, draft.page), input.pageCount - 1))
        update()
    }

    @objc func chooseDraft() {
        let picker = NSOpenPanel()
        picker.title = "保存した作業を開く"
        picker.directoryURL = try? Draft.folder()
        picker.allowedContentTypes = ["pwdraft", "opcdraft"].compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let url = picker.url, confirmDiscard() else { return }
        do { try restoreDraft(url) }
        catch { self.error("作業を開けませんでした。\n" + error.localizedDescription) }
    }
}

func floppyIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
        NSColor.black.setStroke()
        let outline = NSBezierPath()
        outline.move(to: CGPoint(x: 2, y: 1.5))
        for point in [CGPoint(x: 11, y: 1.5), CGPoint(x: 14.5, y: 5),
                      CGPoint(x: 14.5, y: 14.5), CGPoint(x: 1.5, y: 14.5),
                      CGPoint(x: 1.5, y: 1.5)] { outline.line(to: point) }
        outline.close()
        outline.appendRect(NSRect(x: 4, y: 1.5, width: 6, height: 4))
        outline.appendRect(NSRect(x: 4, y: 8.5, width: 8, height: 6))
        outline.lineJoinStyle = .round
        outline.lineWidth = 1.4
        outline.stroke()
        return true
    }
    image.isTemplate = true
    return image
}
