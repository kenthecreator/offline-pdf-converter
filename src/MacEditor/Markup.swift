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

    // Optional for compatibility with drafts saved before direct rotation.
    var angle: CGFloat?
    var cornerRadius: CGFloat?
    var radius: CGFloat { min(cornerRadius ?? 12, min(width,height)/2) }
    var radians: CGFloat { angle ?? 0 }
    var localSize: CGSize {
        if text == nil { return CGSize(width: width, height: height) }
        if text?.isEmpty == true { return CGSize(width: 160, height: ceil(size * 1.5) + 10) }
        let measured = label.size()
        return CGSize(width: ceil(measured.width)+10, height: ceil(measured.height)+10)
    }
    var envelope: CGSize {
        let c = abs(cos(radians)), s = abs(sin(radians)), size = localSize
        return CGSize(width: c*size.width+s*size.height, height: s*size.width+c*size.height)
    }
    func frame(at point: CGPoint, in crop: CGRect) -> CGRect {
        let box = envelope
        let w = min(crop.width, box.width)
        let h = min(crop.height, box.height)
        return CGRect(x: max(crop.minX, min(point.x, crop.maxX - w)),
                      y: max(crop.minY, min(point.y - h, crop.maxY - h)), width: w, height: h)
    }
}

// PDFKit writes the custom drawing into the stamp's PDF appearance stream.
final class Markup: PDFAnnotation {
    var style = MarkStyle()
    // Interactive stamps are painted by LiveMarkup. Only output and
    // thumbnail rendering need their appearance in the PDFKit pass.
    var live: Bool {
        get { !shouldDisplay }
        set { shouldDisplay = !newValue }
    }
    static func rendering<T>(_ pages: [PDFPage], _ body: () -> T) -> T {
        let marks = pages.flatMap { $0.annotations.compactMap { $0 as? Markup } }.filter { $0.live }
        marks.forEach { $0.live = false }
        defer { marks.forEach { $0.live = true } }
        return body()
    }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        paint(in: context)
    }
    func paint(in context: CGContext) {
        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        defer {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let pose = MarkPose(style: style, bounds: self.bounds)
        context.clip(to: self.bounds)
        context.translateBy(x: pose.center.x, y: pose.center.y)
        context.rotate(by: style.radians)
        let bounds = CGRect(x: -pose.size.width/2, y: -pose.size.height/2, width: pose.size.width, height: pose.size.height)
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
        case .rounded: path = NSBezierPath(roundedRect: rect, xRadius: style.radius, yRadius: style.radius)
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
