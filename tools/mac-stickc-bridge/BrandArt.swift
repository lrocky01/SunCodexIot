import AppKit

enum SunBrand {
    static let name = "SunCodexIot"

    // A sun resting on a joystick stem. One silhouette serves the app, window
    // and menu bar; the template image lets macOS handle light/dark contrast.
    static func drawMark(in rect: NSRect, color: NSColor, active: Bool = false) {
        let scale = min(rect.width, rect.height) / 64
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: rect.midX - 32 * scale, yBy: rect.midY - 32 * scale)
        transform.scale(by: scale); transform.concat()
        color.set()
        let head = NSBezierPath(ovalIn: NSRect(x: 21, y: 27, width: 22, height: 22))
        head.lineWidth = 4.5; head.stroke()
        for degree in [0.0, 45, 90, 135, 180, 225, 315] {
            let angle = degree * .pi / 180
            let ray = NSBezierPath()
            ray.lineWidth = 3.5; ray.lineCapStyle = .round
            ray.move(to: NSPoint(x: 32 + 18 * cos(angle), y: 38 + 18 * sin(angle)))
            ray.line(to: NSPoint(x: 32 + 22 * cos(angle), y: 38 + 22 * sin(angle)))
            ray.stroke()
        }
        let stem = NSBezierPath()
        stem.lineWidth = 4.5; stem.lineCapStyle = .round
        stem.move(to: NSPoint(x: 32, y: 26)); stem.line(to: NSPoint(x: 32, y: 15)); stem.stroke()
        NSBezierPath(roundedRect: NSRect(x: 14, y: 6, width: 36, height: 8), xRadius: 4, yRadius: 4).fill()
        if active { NSBezierPath(ovalIn: NSRect(x: 28.5, y: 34.5, width: 7, height: 7)).fill() }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func mark(size: CGFloat, active: Bool = false, template: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawMark(in: rect, color: template ? .black : .labelColor, active: active)
            return true
        }
        image.isTemplate = template
        return image
    }

    static func drawAppIcon(in rect: NSRect) {
        let scale = rect.width / 1024
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform(); transform.scale(by: scale); transform.concat()
        let tile = NSBezierPath(roundedRect: NSRect(x: 48, y: 48, width: 928, height: 928),
                                xRadius: 208, yRadius: 208)
        NSColor.white.setFill(); tile.fill()
        NSColor(calibratedWhite: 0.88, alpha: 1).setStroke(); tile.lineWidth = 2; tile.stroke()
        drawMark(in: NSRect(x: 192, y: 176, width: 640, height: 640), color: .black)
        NSGraphicsContext.restoreGraphicsState()
    }
}
