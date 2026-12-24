import AppKit

/// The menu bar icon: a cat that runs as fast as the machine is loaded. Drawn from a gait, not from pictures: `phase` goes round
/// once per stride, 0 = fully stretched, half = gathered under itself. Monochrome, so macOS tints it like the system's own icons.
enum CatIcon {
    static let size = NSSize(width: 30, height: 22)
    static let frames = 8
    /// The phase of a cat that does not run.
    static let standing = 0.9

    /// `badge`: how many commands wait; nothing at 0. `tint` nil = template.
    static func image(phase: Double, badge: Int, tint: NSColor?) -> NSImage {
        let img = NSImage(size: size, flipped: true) { _ in
            draw(phase: phase, badge: badge, ink: tint ?? .black)
            return true
        }
        img.isTemplate = tint == nil
        return img
    }

    /// Keeps the cat's place in the menu bar while the running one lies over it.
    static var blank: NSImage { NSImage(size: size) }

    /// The same picture as pixels, for a layer.
    static func bitmap(phase: Double, badge: Int, ink: NSColor, scale: CGFloat) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        context.cgContext.translateBy(x: 0, y: size.height * scale)
        context.cgContext.scaleBy(x: scale, y: -scale)
        draw(phase: phase, badge: badge, ink: ink)
        return rep.cgImage
    }

    /// In a flipped context (y down).
    private static func draw(phase: Double, badge n: Int, ink: NSColor) {
        ink.set()
        // With a badge the cat steps down and gets a little smaller, so its head stays whole under the number.
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        if n > 0 { t.translateX(by: 5.6, yBy: 5.2); t.scale(by: 0.765) } else { t.translateX(by: 0, yBy: -1.2) }
        t.concat()
        cat(phase * 2 * .pi)
        NSGraphicsContext.restoreGraphicsState()
        if n > 0 { badge(n, above: 23.6) }
    }

    private static func cat(_ a: Double) {
        let s = cos(a), lift = -0.9 * abs(s)
        let hip = NSPoint(x: 11.2 - 1.1 * s, y: 13.0 + lift - 0.4 * sin(a)), chest = NSPoint(x: 19.4 + 1.2 * s, y: 12.6 + lift + 0.4 * sin(a))
        // Far legs first, a little behind the near ones in the stride.
        legs(hip: hip, chest: chest, a - 0.55, width: 1.5)
        // Back: arches when gathered, flat when stretched.
        let top = NSPoint(x: (hip.x + chest.x) / 2, y: (hip.y + chest.y) / 2 - (s < 0 ? 2.6 * -s : -0.5 * s))
        stamp(hip, top, chest) { t in 2.75 - 0.75 * sin(t * .pi) + 0.1 * t }
        // Tail streams out behind and waves once per stride.
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: hip.x - 1.6, y: hip.y - 0.8))
        tail.curve(to: NSPoint(x: hip.x - 8.6 - 0.6 * s, y: hip.y - 4.2 + 1.7 * sin(a + 0.7)),
                   controlPoint1: NSPoint(x: hip.x - 4.4, y: hip.y - 0.2 - 0.6 * sin(a)), controlPoint2: NSPoint(x: hip.x - 6.0, y: hip.y - 4.6 + 1.2 * sin(a)))
        stroke(tail, 1.8)
        // Neck and head, held steady: cats keep their eyes level.
        let head = NSPoint(x: chest.x + 4.0, y: 9.4 + 0.5 * lift)
        stamp(chest, NSPoint(x: chest.x + 2.4, y: (chest.y + head.y) / 2 - 0.3), head) { t in 2.6 - 0.2 * t }
        NSBezierPath(ovalIn: NSRect(x: head.x - 3.1, y: head.y - 2.8, width: 6.2, height: 5.6)).fill()
        NSBezierPath(ovalIn: NSRect(x: head.x + 0.8, y: head.y - 0.7, width: 3.2, height: 2.8)).fill()
        for (x, lean) in [(-1.9, -0.5), (1.2, 0.3)] {
            let ear = NSBezierPath()
            ear.move(to: NSPoint(x: head.x + x - 1.3, y: head.y - 1.6)); ear.line(to: NSPoint(x: head.x + x + lean, y: head.y - 5.0)); ear.line(to: NSPoint(x: head.x + x + 1.4, y: head.y - 1.9))
            ear.close(); ear.lineJoinStyle = .round; ear.lineWidth = 0.6; ear.fill(); ear.stroke()
        }
        legs(hip: hip, chest: chest, a, width: 1.8)
        cut { NSBezierPath(ovalIn: NSRect(x: head.x + 0.9, y: head.y - 1.2, width: 1.15, height: 1.25)).fill() }
    }

    /// One front and one hind leg. Front legs reach forward when stretched, hind legs push back; the other way round when gathered.
    private static func legs(hip: NSPoint, chest: NSPoint, _ a: Double, width: CGFloat) {
        let front = 1.0 * cos(a), hind = -0.95 * cos(a) + 0.08
        leg(from: NSPoint(x: chest.x - 0.2, y: chest.y + 1.3), upper: front, lower: front - 0.15 - 1.0 * max(0, -sin(a)), width)
        leg(from: NSPoint(x: hip.x + 0.1, y: hip.y + 1.0), upper: hind + 0.35, lower: hind - 0.35 - 0.9 * max(0, sin(a)), width)
    }

    /// Two segments; angles from straight down, positive = forward. Paws never go below the ground.
    private static func leg(from p: NSPoint, upper: Double, lower: Double, _ width: CGFloat) {
        let knee = NSPoint(x: p.x + 3.3 * sin(upper), y: p.y + 3.3 * cos(upper))
        let paw = NSPoint(x: knee.x + 3.5 * sin(lower), y: min(20.6, knee.y + 3.5 * cos(lower)))
        let path = NSBezierPath()
        path.move(to: p); path.line(to: knee); path.line(to: paw); path.line(to: NSPoint(x: paw.x + 0.45, y: paw.y))
        stroke(path, width)
    }

    private static func stroke(_ p: NSBezierPath, _ width: CGFloat) { p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke() }

    /// A soft body: discs along a curve through `b`, their radius a function of the position.
    private static func stamp(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint, _ radius: (Double) -> Double) {
        let path = NSBezierPath()
        path.windingRule = .nonZero
        for i in 0...16 {
            let t = Double(i) / 16, u = 1 - t, m = NSPoint(x: 2 * b.x - (a.x + c.x) / 2, y: 2 * b.y - (a.y + c.y) / 2), r = radius(t)
            path.appendOval(in: NSRect(x: u * u * a.x + 2 * u * t * m.x + t * t * c.x - r, y: u * u * a.y + 2 * u * t * m.y + t * t * c.y - r, width: 2 * r, height: 2 * r))
        }
        path.fill()
    }

    private static func cut(_ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Above the head: a disc with the number cut out of it, so it reads in any menu bar colour.
    private static func badge(_ n: Int, above x: CGFloat) {
        let text = n > 9 ? "9+" : "\(n)", h: CGFloat = 7.8, w: CGFloat = n > 9 ? 11.2 : 7.8, r = NSRect(x: min(x - w / 2, size.width - w), y: 0, width: w, height: h)
        cut { NSBezierPath(roundedRect: r.insetBy(dx: -0.4, dy: -0.4), xRadius: h / 2 + 0.4, yRadius: h / 2 + 0.4).fill() }
        NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 7.2, weight: .heavy), attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let size = text.size(withAttributes: attributes)
        cut { text.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attributes) }
    }
}
