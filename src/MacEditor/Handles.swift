import AppKit
import PDFKit

extension CGPoint {
    func turned(_ radians: CGFloat) -> CGPoint {
        CGPoint(x: x*cos(radians)-y*sin(radians), y: x*sin(radians)+y*cos(radians))
    }
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x+b.x, y: a.y+b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x-b.x, y: a.y-b.y) }
    var length: CGFloat { hypot(x,y) }
    var angle: CGFloat { atan2(y,x) }
}

struct MarkPose {
    var style: MarkStyle
    var bounds: CGRect
    var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    var size: CGSize { style.angle == nil ? bounds.size : style.localSize }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        center + CGPoint(x: size.width*x/2, y: size.height*y/2).turned(style.radians)
    }
    func contains(_ point: CGPoint) -> Bool {
        let p = (point-center).turned(-style.radians)
        return abs(p.x) <= size.width/2 && abs(p.y) <= size.height/2
    }
    func transformed(_ handle: Grip, from start: CGPoint, to end: CGPoint, crop: CGRect, snap: Bool) -> MarkPose? {
        var next = style
        var anchor = center
        let delta = (end-start).turned(-style.radians)
        switch handle {
        case .move:
            anchor = center + (end-start)
        case .radius:
            next.cornerRadius = min(min(size.width,size.height)/2, max(0, style.radius+delta.x))
        case .rotate:
            var angle = style.radians + (end-center).angle - (start-center).angle
            if snap { angle = (angle * 12 / .pi).rounded() * .pi / 12 }
            next.angle = angle.remainder(dividingBy: 2 * .pi)
        case .resize(let x, let y):
            if style.text == nil && style.shape == .line {
                let fixed = point(-x,-y)
                var vector = point(x,y) + (end-start) - fixed
                if snap {
                    vector = CGPoint(x: vector.length, y: 0).turned((vector.angle*4 / .pi).rounded() * .pi / 4)
                }
                let old = point(x,y)-fixed
                guard vector.length > 6 else { return nil }
                let scale = vector.length / max(1,old.length)
                next.width = max(style.thickness+1, size.width*scale)
                next.height = max(style.thickness+1, size.height*scale)
                next.angle = style.radians + vector.angle - old.angle
            } else if style.text != nil {
                let diagonal = CGPoint(x: x*size.width, y: y*size.height)
                let ratio = 1 + (delta.x*diagonal.x + delta.y*diagonal.y)/max(1,diagonal.length*diagonal.length)
                next.size = min(300,max(1,(style.size*ratio).rounded()))
            } else {
                next.width = max(style.thickness+2, size.width + x*delta.x)
                next.height = max(style.thickness+2, size.height + y*delta.y)
                if snap {
                    let sx = next.width / size.width, sy = next.height / size.height
                    let scale = max((style.thickness+2)/min(size.width,size.height), abs(sx-1) >= abs(sy-1) ? sx : sy)
                    next.width = size.width * scale
                    next.height = size.height * scale
                }
            }
            let newSize = next.localSize
            anchor = point(-x,-y) + CGPoint(x: x*newSize.width/2, y: y*newSize.height/2).turned(next.radians)
        case .remove: return nil
        }
        let box = next.envelope
        guard box.width <= crop.width+0.001, box.height <= crop.height+0.001 else { return nil }
        let origin = CGPoint(x: anchor.x-box.width/2, y: anchor.y+box.height/2)
        return MarkPose(style: next, bounds: next.frame(at: origin, in: crop))
    }
}

enum Grip: Equatable {
    case move, rotate, remove, radius, resize(CGFloat,CGFloat)
}

// Handle geometry lives in page coordinates; the controls themselves stay a fixed size on screen.
final class MarkHandles: NSView {
    override var isFlipped: Bool { superview?.isFlipped ?? true }
    private var unit: CGFloat = 1
    private var grips: [(Grip, CGPoint)] = []
    private var corners: [CGPoint] = []
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func configure(_ pose: MarkPose, page: PDFPage, pdf: PDFView, doc: NSView) {
        func position(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            doc.convert(pdf.convert(pose.point(x,y), from: page), from: pdf)
        }
        unit = 1 / max(0.01,pdf.scaleFactor)
        let middle = position(0,0)
        let top = position(0,1)
        let normal = (top-middle).angle
        let outward = CGPoint(x: 26*unit, y: 0).turned(normal)
        var points: [(Grip,CGPoint)] = [(.rotate,top+outward), (.remove,position(1,1)+outward)]
        let line = pose.style.text == nil && pose.style.shape == .line
        corners = [position(-1,1),position(1,1),position(1,-1),position(-1,-1)]
        if line { corners = [corners[0],corners[2]] }
        for x: CGFloat in [-1,0,1] {
            for y: CGFloat in [-1,0,1] where x != 0 || y != 0 {
                if line && x*y != -1 { continue }
                if (pose.style.text != nil || (top-middle).length < 12 || (position(1,0)-middle).length < 12) && x*y == 0 { continue }
                points.append((.resize(x,y),position(x,y)))
            }
        }
        if pose.style.text == nil && pose.style.shape == .rounded {
            // Inset the radius grip so it stays distinct from the corner even at radius zero.
            let topLeft = position(-1,1)
            let along = (position(1,1)-topLeft).angle
            let offset = min((top-topLeft).length,pose.style.radius+10*unit)
            points.append((.radius, topLeft + CGPoint(x: offset,y: 0).turned(along) - CGPoint(x: 12*unit,y: 0).turned(normal)))
        }
        if (points[0].1-points[1].1).length < 25*unit { points[1].1 = points[0].1 + CGPoint(x: 30*unit,y: 0).turned((position(1,0)-middle).angle) }
        let area = (corners+points.map { $0.1 }).reduce(CGRect.null) { $0.union(CGRect(origin: $1,size: CGSize(width: 1,height: 1))) }.insetBy(dx: -14*unit, dy: -14*unit).integral
        frame = area
        bounds = CGRect(origin: .zero, size: CGSize(width: area.width/unit, height: area.height/unit))
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x-area.minX)/unit, y: (p.y-area.minY)/unit) }
        corners = corners.map(local)
        grips = points.map { ($0.0,local($0.1)) }
        needsDisplay = true
    }
    func grip(at event: NSEvent) -> Grip? {
        guard superview != nil else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        return grips.filter { ($0.1-p).length <= ($0.0 == .rotate || $0.0 == .remove ? 12 : 8) }
            .min { ($0.1-p).length < ($1.1-p).length }?.0
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let first = corners.first else { return }
        let path = NSBezierPath()
        path.move(to: first)
        for p in corners.dropFirst() { path.line(to: p) }
        if corners.count == 4 { path.close() }
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 1
        if corners.count == 4 { path.stroke() }
        for (handle,p) in grips {
            let circle = handle == .rotate || handle == .remove
            let r: CGFloat = circle ? 11 : (handle == .radius ? 5 : 4)
            let rect = NSRect(x: p.x-r,y: p.y-r,width: r*2,height: r*2)
            let shape = NSBezierPath(roundedRect: rect, xRadius: circle || handle == .radius ? r : 2, yRadius: circle || handle == .radius ? r : 2)
            (handle == .radius ? NSColor.controlAccentColor : NSColor.white).setFill()
            shape.fill()
            NSColor.controlAccentColor.setStroke()
            shape.stroke()
            if circle {
                let symbol = handle == .remove ? "×" : "↻"
                let attrs: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 16,weight: .medium),
                    .foregroundColor:handle == .remove ? NSColor.systemRed : NSColor.black]
                let size = (symbol as NSString).size(withAttributes: attrs)
                (symbol as NSString).draw(at: CGPoint(x:p.x-size.width/2,y:p.y-size.height/2),withAttributes: attrs)
            }
        }
    }
}
