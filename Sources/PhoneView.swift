import AppKit
import ImageIO

final class PhoneView: NSView {
    var phoneSize: CGSize? {
        didSet { if oldValue != phoneSize { origin = nil } }
    }
    var frameImage: CGImage? {
        didSet {
            if oldValue?.width != frameImage?.width || oldValue?.height != frameImage?.height {
                origin = nil
            }
            needsDisplay = true
        }
    }
    var performInput: (String) -> Void = { _ in }
    var focusComposer: () -> Void = {}
    private var origin: (NSPoint, TimeInterval)?
    private var lastWheel = -1.0
    private var display: NSRect {
        guard let image = frameImage else { return .zero }
        let factor = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let w = CGFloat(image.width) * factor, h = CGFloat(image.height) * factor
        return NSRect(x: (bounds.width-w)/2, y: (bounds.height-h)/2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.085, alpha: 1).setFill()
        bounds.fill()
        if let image = frameImage { NSGraphicsContext.current?.cgContext.draw(image, in: display) }
    }

    // HEVC may scale the phone or letterbox it inside a fixed encoder surface.
    func phonePoint(_ point: NSPoint) -> NSPoint? {
        var box = display
        guard let image = frameImage, box.contains(point) else { return nil }
        let w = phoneSize?.width ?? CGFloat(image.width), h = phoneSize?.height ?? CGFloat(image.height)
        if abs((box.width / box.height) / (w / h) - 1) > 0.005 {
            let factor = min(box.width / w, box.height / h)
            box = box.insetBy(dx: (box.width - w * factor) / 2, dy: (box.height - h * factor) / 2)
            guard box.contains(point) else { return nil }
        }
        let x = min(w - 1, (point.x - box.minX) * w / box.width)
        let y = min(h - 1, (box.maxY - point.y) * h / box.height)
        return NSPoint(x: floor(x), y: floor(y))
    }

    private func location(_ event: NSEvent) -> NSPoint? {
        phonePoint(convert(event.locationInWindow, from: nil))
    }
    override func mouseDown(with event: NSEvent) {
        origin = location(event).map { ($0, event.timestamp) }
    }
    override func mouseUp(with event: NSEvent) {
        defer { origin = nil }
        guard let (start, time) = origin, let end = location(event) else { return }
        let from = "\(Int(start.x)) \(Int(start.y))"
        let duration = event.timestamp - time
        if hypot(end.x - start.x, end.y - start.y) > 20 {
            let ms = max(100, min(800, Int(duration * 1000)))
            performInput("uinput -T -m \(from) \(Int(end.x)) \(Int(end.y)) \(ms)")
        } else if duration > 0.55 {
            performInput("uitest uiInput longClick \(from)")
        } else {
            performInput("uinput -T -c \(from) 45")
        }
        focusComposer()
    }
    override func scrollWheel(with event: NSEvent) {
        guard let p = location(event), let image = frameImage, event.momentumPhase.isEmpty,
              event.timestamp - lastWheel > 0.32, abs(event.scrollingDeltaY) >= 1 else { return }
        lastWheel = event.timestamp
        let h = phoneSize.map { Int($0.height) } ?? image.height, x = Int(p.x)
        let mid = max(h/5, min(4*h/5, Int(p.y)))
        let distance = event.scrollingDeltaY > 0 ? h/7 : -h/7
        performInput("uinput -T -m \(x) \(mid-distance) \(x) \(mid+distance) 280")
    }
}
