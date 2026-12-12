import AppKit
import PDFKit

enum Shape: String, CaseIterable, Codable {
    case rectangle = "四角", rounded = "角丸", ellipse = "丸", line = "線"
}

struct MarkStyle: Codable {
    private var ink = [CGFloat](arrayLiteral: 0, 0.478, 1, 1)
    private var fill: [CGFloat]?
    private static func components(_ color: NSColor) -> [CGFloat] {
        let rgb = color.usingColorSpace(.sRGB) ?? NSColor.black
        return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
    }
    private static func decodeColor(_ values: [CGFloat]) -> NSColor {
        guard values.count == 4 else { return .black }
        return NSColor(srgbRed: values[0], green: values[1], blue: values[2], alpha: values[3])
    }
    var color: NSColor {
        get { Self.decodeColor(ink) }
        set { ink = Self.components(newValue) }
    }
    var background: NSColor? {
        get { fill.map(Self.decodeColor) }
        set { fill = newValue.map(Self.components) }
    }
    init(text: String? = nil, family: String = "Hiragino Sans", size: CGFloat = 16, bold: Bool = false, underline: Bool = false, background: NSColor? = nil, shape: Shape = .rectangle) {
        self.text = text
        self.family = family
        self.size = size
        self.bold = bold
        self.underline = underline
        self.background = background
        self.shape = shape
        self.color = .systemBlue
    }
    var text: String?
    var family = "Hiragino Sans"
    var size: CGFloat = 16
    var bold = false
    var underline = false
    var shape = Shape.rectangle
    var width: CGFloat = 100
    var height: CGFloat = 52
    var thickness: CGFloat = 2

    var label: NSAttributedString {
        let manager = NSFontManager.shared
        let font = manager.font(withFamily: family, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size)
            ?? manager.font(withFamily: family, traits: [], weight: 5, size: size)
            ?? NSFont.systemFont(ofSize: size)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if bold && !manager.traits(of: font).contains(.boldFontMask) { attributes[.strokeWidth] = -3 }
        if underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text ?? "", attributes: attributes)
    }

    func frame(at point: CGPoint, in crop: CGRect) -> CGRect {
        let measured = label.size()
        let w = min(crop.width, text == nil ? width : ceil(measured.width) + 10)
        let h = min(crop.height, text == nil ? height : ceil(measured.height) + 10)
        return CGRect(x: max(crop.minX, min(point.x, crop.maxX - w)),
                      y: max(crop.minY, min(point.y - h, crop.maxY - h)), width: w, height: h)
    }
}

// PDFKit writes the custom drawing into the stamp's PDF appearance stream.
final class Markup: PDFAnnotation {
    var style = MarkStyle()
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        defer {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.clip(to: bounds)
        if style.text != nil {
            style.background?.setFill()
            if style.background != nil { bounds.fill() }
            style.label.draw(at: CGPoint(x: bounds.minX + 5, y: bounds.minY + 5))
            return
        }
        let inset = style.thickness / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path: NSBezierPath
        switch style.shape {
        case .rectangle: path = NSBezierPath(rect: rect)
        case .rounded: path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        case .ellipse: path = NSBezierPath(ovalIn: rect)
        case .line:
            path = NSBezierPath()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.lineCapStyle = .round
        }
        if let fill = style.background, style.shape != .line { fill.setFill(); path.fill() }
        style.color.setStroke()
        path.lineWidth = style.thickness
        path.stroke()
    }
}

extension Editor {
    func options(_ previous: MarkStyle) -> MarkStyle? {
        var style = previous
        let isText = style.text != nil
        let alert = NSAlert()
        alert.messageText = isText ? "文字の設定" : "図形の設定"
        alert.addButton(withTitle: "適用")
        alert.addButton(withTitle: "キャンセル")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        func title(_ value: String) -> NSTextField { NSTextField(labelWithString: value) }
        func number(_ value: CGFloat) -> NSTextField {
            let field = NSTextField(string: String(Int(value)))
            field.widthAnchor.constraint(equalToConstant: 52).isActive = true
            return field
        }
        let color = NSColorWell()
        color.color = style.color
        let background = NSColorWell()
        background.color = style.background ?? .white
        let fill = NSButton(checkboxWithTitle: isText ? "背景色" : "塗りつぶし", target: nil, action: nil)
        fill.state = style.background == nil ? .off : .on
        let field = NSTextField(string: style.text ?? "")
        let fonts = NSPopUpButton()
        let bold = NSButton(checkboxWithTitle: "太字", target: nil, action: nil)
        let underline = NSButton(checkboxWithTitle: "下線", target: nil, action: nil)
        let size = number(style.size)
        let shape = NSSegmentedControl(labels: Shape.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil, action: nil)
        let width = number(style.width), height = number(style.height), thickness = number(style.thickness)
        if isText {
            field.widthAnchor.constraint(equalToConstant: 350).isActive = true
            field.placeholderString = "追加する文字を入力"
            stack.addArrangedSubview(field)
            for family in NSFontManager.shared.availableFontFamilies.sorted() {
                let name = NSFontManager.shared.localizedName(forFamily: family, face: nil)
                let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                item.representedObject = family
                fonts.menu?.addItem(item)
            }
            fonts.selectItem(at: fonts.indexOfItem(withRepresentedObject: style.family))
            fonts.widthAnchor.constraint(equalToConstant: 265).isActive = true
            bold.state = style.bold ? .on : .off
            underline.state = style.underline ? .on : .off
            stack.addArrangedSubview(row([title("フォント"), fonts]))
            stack.addArrangedSubview(row([title("サイズ"), size, title("pt"), bold, underline]))
            stack.addArrangedSubview(row([title("文字色"), color, fill, background]))
            alert.window.initialFirstResponder = field
        } else {
            shape.selectedSegment = Shape.allCases.firstIndex(of: style.shape) ?? 0
            stack.addArrangedSubview(shape)
            stack.addArrangedSubview(row([title("幅"), width, title("高さ"), height, title("pt")]))
            stack.addArrangedSubview(row([title("線の太さ"), thickness, title("pt"), title("線色"), color]))
            stack.addArrangedSubview(row([fill, background, title("（線には適用されません）")]))
        }
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        defer { color.deactivate(); background.deactivate() }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        if isText {
            guard !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            style.text = field.stringValue
            style.family = fonts.selectedItem?.representedObject as? String ?? style.family
            style.bold = bold.state == .on
            style.underline = underline.state == .on
            style.size = CGFloat(min(300, max(1, size.integerValue)))
        } else {
            style.shape = Shape.allCases[shape.selectedSegment]
            style.thickness = CGFloat(min(50, max(1, thickness.integerValue)))
            style.width = max(style.thickness + 1, CGFloat(width.integerValue))
            style.height = max(style.thickness, CGFloat(height.integerValue))
        }
        style.color = color.color
        style.background = fill.state == .on ? background.color : nil
        return style
    }
}
