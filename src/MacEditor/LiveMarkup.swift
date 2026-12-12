import AppKit
import PDFKit

// A viewport-sized overlay avoids magnifying PDFKit's cached stamp bitmaps.
// The page transform includes crop, page rotation, scrolling and zoom.
final class LiveMarkup: NSView {
    weak var pdf: PageView?
    weak var clip: NSClipView?
    weak var typing: Markup?
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
    override func layout() {
        super.layout()
        pdf?.inspector?.positionText()
    }
    func refresh() {
        let next = pdf?.documentView?.enclosingScrollView?.contentView
        if clip !== next {
            if let clip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
            clip = next
            if let next {
                next.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: next)
            }
        }
        pdf?.inspector?.positionText()
        needsDisplay = true
    }
    @objc private func scrolled() { refresh() }
    override func draw(_ dirtyRect: NSRect) {
        guard let pdf, let page = pdf.currentPage, let context = NSGraphicsContext.current?.cgContext else { return }
        func project(_ p: CGPoint) -> CGPoint { convert(pdf.convert(p, from: page), from: pdf) }
        let origin = project(.zero)
        let x = project(CGPoint(x: 1, y: 0))-origin
        let y = project(CGPoint(x: 0, y: 1))-origin
        context.saveGState()
        defer { context.restoreGState() }
        // Clip in view coordinates before applying the zoomed page transform.
        var viewport = bounds.intersection(convert(pdf.bounds, from: pdf))
        if let clip { viewport = viewport.intersection(convert(clip.bounds, from: clip)) }
        guard !viewport.isEmpty else { return }
        context.clip(to: viewport)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(true)
        context.concatenate(CGAffineTransform(a:x.x,b:x.y,c:y.x,d:y.y,tx:origin.x,ty:origin.y))
        context.clip(to: page.bounds(for: .cropBox))
        for case let item as Markup in page.annotations {
            if item !== typing { item.paint(in: context) }
        }
        if pdf.group.count > 1 {
            let scale = max(0.01,pdf.scaleFactor)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5/scale)
            context.setLineDash(phase: 0, lengths: [5/scale,3/scale])
            for mark in pdf.group {
                let p = MarkPose(style:mark.style,bounds:mark.bounds)
                context.move(to:p.point(-1,1))
                for v in [p.point(1,1),p.point(1,-1),p.point(-1,-1)] { context.addLine(to:v) }
                context.closePath()
                context.strokePath()
            }
        }
    }
}

extension PageView {
    func toggleGroup(_ mark: Markup) {
        if group.isEmpty, let active = inspector?.selected { group = [active] }
        if let i = group.firstIndex(where: { $0 === mark }) { group.remove(at:i) }
        else { group.append(mark) }
        let items = group
        inspector?.select(items.count == 1 ? items[0] : nil)
        if items.count > 1 {
            group = items
            inspector?.showCount(items.count)
        }
        live.refresh()
    }

    func moveGroup(_ initial: [(Markup,CGRect)], by delta: CGPoint, within crop: CGRect) {
        let box = initial.reduce(CGRect.null) { $0.union($1.1) }
        let dx = max(crop.minX-box.minX, min(crop.maxX-box.maxX,delta.x))
        let dy = max(crop.minY-box.minY, min(crop.maxY-box.maxY,delta.y))
        for (item,rect) in initial { item.bounds = rect.offsetBy(dx: dx, dy: dy) }
        live.refresh()
    }
}
