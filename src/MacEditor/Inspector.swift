import AppKit
import PDFKit

private final class InspectorCanvas: NSView {
    override var isFlipped: Bool { true }
}

private final class MeasureField: NSStackView {
    let field = NSTextField()
    let step = NSStepper()
    var changed: (() -> Void)?
    var value: CGFloat {
        get { CGFloat(step.doubleValue) }
        set {
            step.doubleValue = Double(newValue)
            // Keep the full geometry in the model and fit the readout to five characters.
            let n = step.doubleValue
            field.stringValue = String(format: "%g", n >= 999.95 ? n.rounded() : (n*10).rounded()/10)
            field.toolTip = String(format: "%.2f pt", n)
        }
    }
    convenience init(_ initial: Int, max: Int) {
        self.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 3
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.widthAnchor.constraint(equalToConstant: 53).isActive = true
        field.cell?.sendsActionOnEndEditing = true
        step.minValue = 1
        step.maxValue = Double(max)
        step.valueWraps = false
        step.controlSize = .small
        for control: NSControl in [field, step] {
            control.target = self
            control.action = #selector(commit(_:))
            addArrangedSubview(control)
        }
        value = CGFloat(initial)
    }
    @objc func commit(_ sender: NSControl) {
        let before = field.stringValue
        if sender === field, let n = Double(before), n.isFinite {
            step.doubleValue = min(step.maxValue, max(1, n))
        }
        value = CGFloat(step.doubleValue)
        if sender === step || Double(before)?.isFinite == true { changed?() }
    }
}

private final class ColorField: NSStackView {
    let well = NSColorWell()
    let code = NSTextField()
    var changed: (() -> Void)?
    private var optional = false
    var color: NSColor? {
        get { optional && code.stringValue == "なし" ? nil : well.color }
        set {
            well.color = newValue ?? .clear
            if let rgb = newValue?.usingColorSpace(.sRGB) {
                code.stringValue = String(format: "#%02X%02X%02X", Int(round(rgb.redComponent*255)),
                                          Int(round(rgb.greenComponent*255)), Int(round(rgb.blueComponent*255)))
            } else { code.stringValue = "なし" }
        }
    }
    convenience init(_ name: String, optional: Bool = false) {
        self.init(frame: .zero)
        self.optional = optional
        alignment = .centerY
        orientation = .horizontal
        spacing = 6
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 12)
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        addArrangedSubview(label)
        well.colorWellStyle = .minimal
        well.widthAnchor.constraint(equalToConstant: 28).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        well.toolTip = name + "を選択"
        code.bezelStyle = .roundedBezel
        code.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        code.cell?.sendsActionOnEndEditing = true
        code.widthAnchor.constraint(equalToConstant: 90).isActive = true
        for control: NSControl in [well, code] {
            control.target = self
            control.action = #selector(commit(_:))
            control.setAccessibilityLabel(name)
            addArrangedSubview(control)
        }
        if optional {
            let clear = NSButton(image: NSImage(systemSymbolName: "nosign", accessibilityDescription: "なし")!,
                                 target: self, action: #selector(commit(_:)))
            clear.isBordered = false
            clear.toolTip = name + "をなしにする"
            addArrangedSubview(clear)
        }
    }
    @objc func commit(_ sender: NSControl) {
        if sender === well { color = well.color }
        else if sender === code {
            let s = code.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
            if s.count == 6, let rgb = Int(s, radix: 16), rgb >= 0 {
                color = NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255,
                                blue: CGFloat(rgb & 255)/255, alpha: 1)
            } else if optional && (s.isEmpty || s == "なし") { color = nil }
            else { color = optional && well.color == .clear ? nil : well.color; NSSound.beep(); return }
        } else { color = nil }
        changed?()
    }
}

final class MarkInspector: NSObject, NSTextFieldDelegate {
    unowned let editor: Editor
    let panel = NSVisualEffectView()
    let text = NSTextField()
    let shape = PreviewSegments(labels: ["四角", "角丸", "丸", "線"])
    private let font = NSPopUpButton()
    private let size = MeasureField(16, max: 300)
    private let thickness = MeasureField(2, max: 50)
    private let width = MeasureField(100, max: 3000)
    private let height = MeasureField(52, max: 3000)
    private let ink = ColorField("文字色")
    private let back = ColorField("背景色", optional: true)
    private let stroke = ColorField("線の色")
    private let fill = ColorField("塗りつぶし", optional: true)
    private let status = NSTextField(labelWithString: "要素を選択")
    private let scroll = NSScrollView()
    private let bold = PreviewPill(title: "B", target: nil, action: nil)
    private let underline = PreviewPill(title: "U", target: nil, action: nil)
    let outline = MarkHandles()
    private var controls: [NSButton] = []
    private(set) weak var selected: Markup?
    private var requested = false
    private var loading = false
    private var editingText = false

    init(_ editor: Editor) {
        self.editor = editor
        super.init()
        panel.material = .sidebar
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 18
        panel.layer?.masksToBounds = true
        panel.widthAnchor.constraint(equalToConstant: 266).isActive = true
        panel.isHidden = true
        let heading = caption("文字と図形", 15, .semibold)
        let done = action("完了", #selector(close))
        let header = editor.row([heading, NSView(), done])
        let canvas = InspectorCanvas()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        func add(_ view: NSView, wide: Bool = false) {
            stack.addArrangedSubview(view)
            if wide { view.widthAnchor.constraint(equalToConstant: 230).isActive = true }
        }
        func rule() {
            let line = NSBox()
            line.boxType = .separator
            add(line, wide: true)
        }
        let addText = action("＋  テキストボックスを追加", #selector(insertText))
        addText.primary = true
        add(addText, wide: true)
        text.isBordered = false
        text.focusRingType = .none
        text.usesSingleLineMode = true
        text.lineBreakMode = .byClipping
        text.delegate = self

        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            let label = NSFontManager.shared.localizedName(forFamily: family, face: nil)
            let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            item.representedObject = family
            font.menu?.addItem(item)
        }
        font.target = self
        font.action = #selector(textChanged)
        font.cell?.lineBreakMode = .byTruncatingTail
        font.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add(caption("フォント"))
        add(font, wide: true)
        for b in [bold, underline] {
            b.font = .boldSystemFont(ofSize: 13)
            b.isBordered = false
            b.target = self
            b.action = #selector(toggle(_:))
            b.toolTip = b === bold ? "太字" : "下線"
            b.widthAnchor.constraint(equalToConstant: 38).isActive = true
        }
        add(editor.row([size, caption("pt"), NSView(), bold, underline]), wide: true)
        add(ink)
        add(back)
        rule()
        add(caption("図形", 13, .semibold))
        shape.distribution = .fillEqually
        add(editor.glass(shape), wide: true)
        add(action("＋  図形を追加", #selector(insertShape)), wide: true)
        add(fill)
        add(stroke)
        add(editor.row([caption("線の太さ"), NSView(), thickness, caption("pt")]), wide: true)
        add(editor.row([caption("幅"), width, NSView(), caption("高さ"), height]), wide: true)
        rule()
        let hint = NSTextField(wrappingLabelWithString: "枠でサイズ変更、↻で回転（Shiftで15°刻み）。角丸は内側の●で調整できます。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        add(hint, wide: true)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        canvas.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        canvas.frame.size = NSSize(width: 240, height: stack.fittingSize.height + 16)
        stack.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 6).isActive = true
        stack.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 3).isActive = true
        scroll.documentView = canvas
        controls = [action("複製", #selector(duplicate)), action("削除", #selector(remove))]
        status.font = .systemFont(ofSize: 11, weight: .medium)
        status.textColor = .secondaryLabelColor
        let bottom = editor.row([status, NSView()] + controls)
        for view in [header, scroll, bottom] {
            panel.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14).isActive = true
            view.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12).isActive = true
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -12)
        ])
        size.changed = { [weak self] in self?.textChanged() }
        for field in [ink, back] { field.changed = { [weak self] in self?.textChanged() } }
        for field in [width, height, thickness] { field.changed = { [weak self] in self?.shapeChanged() } }
        for field in [fill, stroke] { field.changed = { [weak self] in self?.shapeChanged() } }
        shape.onChange = { [weak self] in self?.shapeChanged() }
        reset()
        NotificationCenter.default.addObserver(self, selector: #selector(positionOutline),
                                                name: .PDFViewScaleChanged, object: editor.pdf)
    }
    func reset() {
        requested = false
        panel.isHidden = true
        select(nil)
        var t = MarkStyle(text: "")
        t.color = .black
        show(t)
        show(MarkStyle())

    }

    private func caption(_ s: String, _ size: CGFloat = 12, _ weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: s)
        field.font = .systemFont(ofSize: size, weight: weight)
        return field
    }
    private func action(_ name: String, _ selector: Selector) -> PreviewPill {
        let b = PreviewPill(title: name, target: self, action: selector)
        b.isBordered = false
        b.font = .systemFont(ofSize: 12, weight: .medium)
        return b
    }
    @objc func close() { setOpen(false) }
    func setOpen(_ open: Bool) {
        requested = open
        if !open { editor.window.makeFirstResponder(nil); select(nil) }
        sync()
        editor.window.contentView?.layoutSubtreeIfNeeded()
        positionOutline()
    }
    func sync() {
        let visible = requested && editor.canEdit && editor.modes.selectedSegment == 0
        if panel.isHidden == visible { panel.isHidden = !visible }
        editor.buttons["inspect"]?.state = visible ? .on : .off
        let pdf = editor.pdf
        let validGroup = pdf.group.count > 1 && pdf.group.allSatisfy { $0.page === pdf.currentPage && pdf.marks.contains(ObjectIdentifier($0)) }
        if !visible || (!validGroup && (selected == nil || selected?.page !== pdf.currentPage || selected.map({ !pdf.marks.contains(ObjectIdentifier($0)) }) == true)) {
            select(nil)
        }
        positionOutline()
    }
    @objc func positionOutline() {
        editor.pdf.live.refresh()
        guard let mark = selected, let page = mark.page, let doc = editor.pdf.documentView else {
            outline.removeFromSuperview()
            return
        }
        if outline.superview !== doc { doc.addSubview(outline) }
        outline.configure(MarkPose(style: mark.style, bounds: mark.bounds), page: page, pdf: editor.pdf, doc: doc)
    }
    func showCount(_ count: Int) { status.stringValue = "\(count)個を選択中" }
    func select(_ mark: Markup?) {
        if selected !== mark { endTyping() }
        editor.pdf.group.removeAll()
        selected = mark
        controls.forEach { $0.isEnabled = mark != nil }
        status.stringValue = mark.map { $0.style.text == nil ? "図形を編集中" : "文字を編集中" } ?? "選択なし"
        if let mark {
            if panel.isHidden { setOpen(true) }
            show(mark.style)
            let y = mark.style.text == nil ? max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height) : 0
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        }
        positionOutline()
    }
    func show(_ s: MarkStyle) {
        loading = true
        defer { loading = false }
        if let value = s.text {
            text.stringValue = value
            font.selectItem(at: font.indexOfItem(withRepresentedObject: s.family))
            size.value = s.size
            bold.state = s.bold ? .on : .off
            underline.state = s.underline ? .on : .off
            ink.color = s.color
            back.color = s.background
        } else {
            shape.selectedSegment = Shape.allCases.firstIndex(of: s.shape) ?? 0
            width.value = s.width
            height.value = s.height
            thickness.value = s.thickness
            stroke.color = s.color
            fill.color = s.background
            fill.isHidden = s.shape == .line
        }
    }
    private func style(_ isText: Bool) -> MarkStyle {
        if isText {
            var s = MarkStyle(text: text.stringValue, family: font.selectedItem?.representedObject as? String ?? "Hiragino Sans",
                              size: size.value, bold: bold.state == .on, underline: underline.state == .on, background: back.color)
            s.color = ink.color ?? .black
            return s
        }
        var s = MarkStyle(background: fill.color, shape: Shape.allCases[shape.selectedSegment])
        s.color = stroke.color ?? .black
        s.thickness = thickness.value
        s.width = max(width.value, s.thickness + 1)
        s.height = max(height.value, s.thickness + 1)
        return s
    }
    @objc func toggle(_ sender: NSButton) {
        sender.state = sender.state == .on ? .off : .on
        textChanged()
    }
    func controlTextDidChange(_ obj: Notification) {
        guard editor.pdf.live.typing === selected, (text.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        editingText = true
        textChanged()
        editingText = false
    }
    @objc func textChanged() { change(true) }
    @objc func shapeChanged() {
        fill.isHidden = Shape.allCases[shape.selectedSegment] == .line
        change(false)
    }
    private func change(_ isText: Bool) {
        guard !loading, let mark = selected, let page = mark.page, (mark.style.text != nil) == isText else { return }
        let previous = mark.style, old = mark.bounds
        var next = style(isText)
        next.angle = previous.angle
        next.cornerRadius = previous.cornerRadius
        let frame = next.frame(at: CGPoint(x: old.minX, y: old.maxY), in: page.bounds(for: .cropBox))
        let row = editor.index
        func apply(_ owner: MarkInspector?, _ s: MarkStyle, _ bounds: CGRect) {
            guard let owner else { return }
            mark.style = s
            mark.contents = s.text
            mark.bounds = bounds
            if owner.selected === mark && !owner.editingText { owner.show(s) }
            owner.editor.redraw(row, page)
        }
        editor.edit({ [weak self] in apply(self, next, frame) }, undo: { [weak self] in apply(self, previous, old) })
    }
    @objc func insertText() {
        var s = style(true)
        s.text = ""
        insert(s)
        if let mark = selected { beginTyping(mark) }
    }
    func beginTyping(_ mark: Markup) {
        guard let value = mark.style.text else { return }
        endTyping()
        select(mark)
        let live = editor.pdf.live
        live.typing = mark
        live.clipsToBounds = true
        live.addSubview(text)
        text.stringValue = value
        live.refresh()
        text.selectText(nil)
    }
    func positionText() {
        let pdf = editor.pdf, live = pdf.live
        guard let mark = live.typing, let page = mark.page else { return }
        let pose = MarkPose(style: mark.style, bounds: mark.bounds)
        func point(_ p: CGPoint) -> CGPoint { live.convert(pdf.convert(p, from: page), from: pdf) }
        let origin = point(pose.point(-1,-1))
        let edge = point(pose.point(1,-1)) - origin
        let scale = pdf.scaleFactor
        let s = mark.style
        let font = (s.text?.isEmpty == false ? s.label.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil)
            ?? NSFontManager.shared.font(withFamily: s.family, traits: s.bold ? .boldFontMask : [], weight: 5, size: s.size)
            ?? NSFont.systemFont(ofSize: s.size)
        let scaled = NSFontManager.shared.convert(font, toSize: s.size * scale)
        if text.font != scaled { text.font = scaled }
        text.textColor = s.color
        text.drawsBackground = true
        text.backgroundColor = s.background ?? .white
        text.frameRotation = 0
        text.frame = CGRect(origin: origin + CGPoint(x: 2*scale, y: 2*scale).turned(edge.angle),
                            size: CGSize(width: max(8,edge.length-4*scale), height: max(8,(pose.size.height-4)*scale)))
        text.frameRotation = edge.angle * 180 / .pi
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard editor.pdf.live.typing != nil else { return }
        if selected?.style.text != text.stringValue { textChanged() }
        endTyping()
    }
    func endTyping() {
        let live = editor.pdf.live
        guard live.typing != nil else { return }
        if text.currentEditor() != nil { editor.window.makeFirstResponder(nil) }
        live.typing = nil
        text.removeFromSuperview()
        live.needsDisplay = true
    }
    @objc func insertShape() { insert(style(false)) }
    private func insert(_ s: MarkStyle, at point: CGPoint? = nil) {
        guard let page = editor.pdf.currentPage else { return }
        let crop = page.bounds(for: .cropBox)
        let visible = editor.pdf.convert(editor.pdf.visibleRect, to: page).intersection(crop)
        let box = visible.isEmpty ? crop : visible
        let frame = s.frame(at: .zero, in: crop)
        let delta = CGFloat(editor.pdf.marks.count % 6) * 12
        let origin = point ?? CGPoint(x: box.midX-frame.width/2+delta, y: box.midY+frame.height/2-delta)
        editor.place(page, origin, supplied: s)
    }
    @objc func duplicate() {
        guard let mark = selected else { return }
        insert(mark.style, at: CGPoint(x: mark.bounds.minX + 14, y: mark.bounds.maxY - 14))
    }
    @objc func remove() {
        guard let mark = selected, let page = mark.page else { return }
        let row = editor.index
        select(nil)
        editor.edit({ [weak editor] in
            page.removeAnnotation(mark)
            editor?.pdf.marks.remove(ObjectIdentifier(mark))
            editor?.redraw(row, page)
        }, undo: { [weak editor] in
            page.addAnnotation(mark)
            editor?.pdf.marks.insert(ObjectIdentifier(mark))
            editor?.redraw(row, page)
        })
    }
}
