import AppKit

enum HeliarcAssets {
    static let menuBarIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon@2x", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    /// Procedurally renders the Heliarc vector logo directly from its 10 geometry primitives
    /// (matching `Resources/HeliarcLogo.svg`) with zero bundled PNG bloat or decoded icon memory.
    static func renderLogo(size: CGFloat = 44) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = rect.width / 1024.0
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)

            // 6 white rounded-capsule petals rotated around (512, 512)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            let petalRect = CGRect(x: 401, y: 101, width: 222, height: 522)
            let petalPath = CGPath(roundedRect: petalRect, cornerWidth: 111, cornerHeight: 111, transform: nil)
            for step in 0..<6 {
                ctx.saveGState()
                ctx.translateBy(x: 512, y: 512)
                ctx.rotate(by: CGFloat(step) * .pi / 3.0)
                ctx.translateBy(x: -512, y: -512)
                ctx.addPath(petalPath)
                ctx.fillPath()
                ctx.restoreGState()
            }

            ctx.setLineWidth(170)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            func strokeLine(_ p1: CGPoint, _ p2: CGPoint, r: CGFloat, g: CGFloat, b: CGFloat) {
                ctx.setStrokeColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
                ctx.beginPath()
                ctx.move(to: p1)
                ctx.addLine(to: p2)
                ctx.strokePath()
            }

            // #3210B8
            strokeLine(CGPoint(x: 512, y: 512), CGPoint(x: 512, y: 812), r: 0x32 / 255.0, g: 0x10 / 255.0, b: 0xB8 / 255.0)
            // #F6A3A7
            strokeLine(CGPoint(x: 512, y: 512), CGPoint(x: 771.807621, y: 362), r: 0xF6 / 255.0, g: 0xA3 / 255.0, b: 0xA7 / 255.0)
            // #1265FF
            strokeLine(CGPoint(x: 252.192379, y: 362), CGPoint(x: 771.807621, y: 662), r: 0x12 / 255.0, g: 0x65 / 255.0, b: 0xFF / 255.0)

            // #FF3153 arc path: M 512 212 L 512 394 A 204.382 204.382 0 0 1 409.809 571 L 252.192 662
            // Center of circle tangent to vertical line x=512 at (512, 394): (512 - R, 394) = (307.618, 394)
            let radius: CGFloat = 204.381995
            let center = CGPoint(x: 512 - radius, y: 394)
            ctx.setStrokeColor(CGColor(srgbRed: 0xFF / 255.0, green: 0x31 / 255.0, blue: 0x53 / 255.0, alpha: 1))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 512, y: 212))
            ctx.addLine(to: CGPoint(x: 512, y: 394))
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi / 3.0, clockwise: false)
            ctx.addLine(to: CGPoint(x: 252.192379, y: 662))
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        return image
    }
}
