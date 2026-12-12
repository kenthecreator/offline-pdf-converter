import AppKit
import PDFKit
import Vision

final class ToolbarFade: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        let mask = CAGradientLayer()
        mask.frame = bounds
        mask.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.startPoint = CGPoint(x: 0.5, y: isFlipped ? 0 : 1)
        mask.endPoint = CGPoint(x: 0.5, y: isFlipped ? 1 : 0)
        layer?.mask = mask
    }
}

extension Editor {
    func installWorkspace(_ root: NSView, icon: NSView, header: NSView) {
        let name = NSTextField(labelWithString: "Offline PDF Converter")
        name.font = .boldSystemFont(ofSize: 18)
        let version = NSTextField(labelWithString: "v6.0")
        version.font = .systemFont(ofSize: 12)
        version.textColor = .secondaryLabelColor
        modes.target = self
        modes.action = #selector(changeMode)
        modes.selectedSegment = 0
        modes.controlSize = .regular
        modes.segmentStyle = .capsule
        for i in 0..<3 { modes.setWidth(92, forSegment: i) }
        let home = button("standard", "通常版", #selector(openStandard), icon: "house")
        home.imagePosition = .imageLeading
        home.toolTip = "通常版を開く"
        home.setAccessibilityLabel("通常版を開く")
        let bar = row([icon, name, version, NSView(), glass(modes),
            home,
            button("theme", "ライト／ダーク", #selector(theme), icon: "circle.lefthalf.filled")], spacing: 10)
        root.addSubview(bar)
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 52),
            bar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            header.topAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
    }

    @objc func changeMode() {
        tools.selectedSegment = 0
        update()
    }

    func updateWorkspace(_ active: Bool) {
        let mode = modes.selectedSegment
        // Keep inactive glass layers out of the PDF overlay.
        for (i, child) in toolbarGroups.enumerated() {
            let visible = i < 3 ? mode == 0 : mode == i - 2
            if visible && child.superview == nil { toolbar.addArrangedSubview(child) }
            if !visible && child.superview != nil {
                toolbar.removeArrangedSubview(child)
                child.removeFromSuperview()
            }
        }
        let allowed = active && document?.allowsCopying == true
        buttons["image"]?.isEnabled = allowed
        buttons["recognize"]?.isEnabled = allowed && !recognizing
        for key in ["up", "down", "delete", "metadata", "undo", "redo", "save"] {
            buttons[key]?.isHidden = mode != 0
        }
    }

    func renderedPage() -> CGImage? {
        guard document?.allowsCopying == true, let page = pdf.currentPage else { return nil }
        let size = page.bounds(for: .cropBox).size
        let scale = min(2, 3600 / max(1, size.width, size.height))
        let image = page.thumbnail(of: NSSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    @objc func exportImage() {
        guard let image = renderedPage() else { error("ページを画像にできませんでした。"); return }
        let png = format.indexOfSelectedItem == 0
        let panel = NSSavePanel()
        panel.allowedContentTypes = [png ? .png : .jpeg]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = (source?.deletingPathExtension().lastPathComponent ?? "PDF") + "-\(index + 1)." + (png ? "png" : "jpg")
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            do {
                guard let data = NSBitmapImageRep(cgImage: image).representation(using: png ? .png : .jpeg, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } catch { self?.error(error.localizedDescription) }
        }
    }

    @objc func recognizePage() {
        guard !recognizing, let image = renderedPage() else { return }
        let label = "\(filename.stringValue) · \(index + 1)ページ"
        let languages = [["ja-JP","en-US"], ["ja-JP"], ["en-US"]][language.indexOfSelectedItem]
        recognizing = true
        buttons["recognize"]?.title = "認識中…"
        update()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = languages
                try VNImageRequestHandler(cgImage: image).perform([request])
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.recognizing = false
                self.buttons["recognize"]?.title = "このページを文字認識"
                self.update()
                guard self.window.isVisible else { return }
                switch result {
                case .failure(let failure): self.error(failure.localizedDescription)
                case .success(let text):
                    let alert = NSAlert()
                    alert.messageText = "認識結果"
                    alert.informativeText = label
                    let scroll = NSTextView.scrollableTextView()
                    scroll.frame.size = NSSize(width: 430, height: 250)
                    let view = scroll.documentView as? NSTextView
                    view?.isEditable = false
                    view?.string = text.isEmpty ? "文字が見つかりませんでした。" : text
                    alert.accessoryView = scroll
                    alert.addButton(withTitle: "閉じる")
                    if !text.isEmpty { alert.addButton(withTitle: "コピー") }
                    alert.beginSheetModal(for: self.window) { response in
                        if response == .alertSecondButtonReturn {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                    }
                }
            }
        }
    }
}

// Same neutral canvas and inverted primary action as MainWindow.ThemePalette.
let previewCanvas = NSColor(name: nil) { appearance in
    NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 25/255 : 242/255, alpha: 1)
}

final class PreviewPill: NSButton {
    var primary = false
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: imagePosition == .imageOnly ? 28 : size.width + 16,
                      height: max(26, size.height))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.75, dy: 1)
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height/2, yRadius: rect.height/2)
        let tone: CGFloat = primary ? (dark ? 229 : 44) : (dark ? 52 : 237)
        NSColor(white: tone/255, alpha: isEnabled ? (primary ? 1 : 0.78) : 0.38).setFill()
        pill.fill()
        let shine: CGFloat = primary || dark ? 0.12 : 0.60
        NSGradient(colors: [.white.withAlphaComponent(shine), .clear,
                            .black.withAlphaComponent(0.06)])?.draw(in: pill, angle: isFlipped ? 90 : -90)
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            pill.fill()
        }
        NSColor(white: dark ? 1 : 0.45, alpha: 0.24).setStroke()
        pill.lineWidth = 0.8
        pill.stroke()
        super.draw(dirtyRect)
    }
}
