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
        let preview = NSTextField(labelWithString: "Preview")
        preview.font = .systemFont(ofSize: 18, weight: .regular)
        let version = NSTextField(labelWithString: "v6.0")
        version.font = .systemFont(ofSize: 12)
        version.textColor = .secondaryLabelColor
        modes.onChange = { [weak self] in self?.changeMode() }
        modes.selectedSegment = 0
        modes.distribution = .fillEqually
        modes.widthAnchor.constraint(equalToConstant: 258).isActive = true
        let home = button("standard", "通常版", #selector(openStandard), icon: "house")
        home.imagePosition = .imageLeading
        home.toolTip = "通常版を開く"
        home.setAccessibilityLabel("通常版を開く")
        let bar = row([icon, name, preview, version, NSView(), glass(modes),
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
        let image = Markup.rendering([page]) { page.thumbnail(of: NSSize(width: size.width * scale, height: size.height * scale), for: .cropBox) }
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

final class PreviewPageRow: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.21 : 0.12).setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 10, yRadius: 10)
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.45).setStroke()
        path.stroke()
    }
}

// A group owns one glass surface. Only the selected segment draws a resting face.
final class PreviewSegments: NSStackView {
    var onChange: (() -> Void)?
    var selectedSegment = 0 {
        didSet {
            for case let button as PreviewPill in arrangedSubviews {
                button.state = button.tag == selectedSegment ? .on : .off
                button.needsDisplay = true
            }
        }
    }

    convenience init(labels: [String]) {
        self.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 2
        for (index, label) in labels.enumerated() {
            let button = PreviewPill(title: label, target: self, action: #selector(selectItem(_:)))
            button.isBordered = false
            button.grouped = true
            button.tag = index
            button.state = index == 0 ? .on : .off
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            addArrangedSubview(button)
        }
    }

    @objc private func selectItem(_ sender: NSButton) {
        selectedSegment = sender.tag
        onChange?()
    }

    func setEnabled(_ enabled: Bool, forSegment index: Int) {
        (arrangedSubviews[index] as? NSButton)?.isEnabled = enabled
    }
}

final class PreviewPill: NSButton {
    var primary = false
    var grouped = false
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private var iconOnly: Bool { imagePosition == .imageOnly }
    private var labelFont: NSFont { font ?? .systemFont(ofSize: 12) }
    private var labelSize: NSSize {
        iconOnly ? .zero : (title as NSString).size(withAttributes: [.font: labelFont])
    }
    private var contentWidth: CGFloat {
        ceil(labelSize.width) + (image == nil ? 0 : (iconOnly ? 15 : 21))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: iconOnly ? 28 : contentWidth + 24, height: 28)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let h = min(28, bounds.height, bounds.width)
        let w = iconOnly ? h : bounds.width
        let rect = NSRect(x: bounds.midX-w/2, y: bounds.midY-h/2, width: w, height: h).insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height/2, yRadius: rect.height/2)
        let selected = state == .on
        if !grouped || selected {
            let tone: CGFloat = primary ? (dark ? 229 : 44) : (dark ? (selected ? 72 : 52) : (selected ? 255 : 235))
            NSColor(white: tone/255, alpha: isEnabled ? 0.97 : 0.45).setFill()
            pill.fill()
            NSGradient(starting: .white.withAlphaComponent(dark || primary ? 0.08 : 0.45),
                       ending: .clear)?.draw(in: pill, angle: isFlipped ? 90 : -90)
            NSColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.12).setStroke()
            pill.stroke()
        }
        if isEnabled && (hovered || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.065).setFill()
            pill.fill()
        }
        let ink: NSColor = !isEnabled ? .disabledControlTextColor : primary ? (dark ? .black : .white) : .labelColor
        var x = round(bounds.midX - contentWidth/2)
        if let image {
            let scale = 15 / max(1, image.size.width, image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let target = NSRect(x: x + (15-size.width)/2, y: bounds.midY-size.height/2, width: size.width, height: size.height)
            let context = NSGraphicsContext.current?.cgContext
            context?.beginTransparencyLayer(auxiliaryInfo: nil)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            ink.setFill()
            target.fill(using: .sourceIn)
            context?.endTransparencyLayer()
            x += 21
        }
        if !iconOnly {
            (title as NSString).draw(at: NSPoint(x: x, y: round(bounds.midY-labelSize.height/2)),
                                     withAttributes: [.font: labelFont, .foregroundColor: ink])
        }
    }
}
