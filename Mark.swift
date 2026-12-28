import AppKit

enum Mark {
    static func image(_ size: CGFloat, template: Bool = false, inset: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.scaleBy(x: rect.width / 100, y: rect.height / 100)
            if inset {
                g.translateBy(x: 9, y: 9)
                g.scaleBy(x: 0.82, y: 0.82)
            }
            if !template {
                let box = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                       xRadius: 23, yRadius: 23)
                g.saveGState()
                if inset {
                    g.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: NSColor.black.withAlphaComponent(0.28).cgColor)
                }
                NSColor.systemGreen.setFill()
                box.fill()
                g.restoreGState()
                NSGradient(colors: [
                    NSColor(srgbRed: 0.07, green: 0.83, blue: 0.58, alpha: 1),
                    NSColor(srgbRed: 0.00, green: 0.51, blue: 0.37, alpha: 1)
                ])!.draw(in: box, angle: 78)
                NSColor.white.withAlphaComponent(0.18).setStroke()
                box.lineWidth = 1.4
                box.stroke()
                g.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 2,
                            color: NSColor.black.withAlphaComponent(0.12).cgColor)
            } else {
                g.translateBy(x: -16, y: -16)
                g.scaleBy(x: 1.32, y: 1.32)
            }
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            g.setFillColor((template ? NSColor.black : NSColor.white).cgColor)
            g.move(to: CGPoint(x: 50, y: 18))
            g.addCurve(to: CGPoint(x: 85, y: 46), control1: CGPoint(x: 71, y: 18), control2: CGPoint(x: 85, y: 29))
            g.addCurve(to: CGPoint(x: 50, y: 75), control1: CGPoint(x: 85, y: 63), control2: CGPoint(x: 71, y: 75))
            g.addCurve(to: CGPoint(x: 42, y: 74.4), control1: CGPoint(x: 47, y: 75), control2: CGPoint(x: 44, y: 74.8))
            g.addCurve(to: CGPoint(x: 23, y: 82), control1: CGPoint(x: 36, y: 79.5), control2: CGPoint(x: 29, y: 82))
            g.addQuadCurve(to: CGPoint(x: 21.5, y: 79), control: CGPoint(x: 19.5, y: 82))
            g.addCurve(to: CGPoint(x: 27, y: 68), control1: CGPoint(x: 24, y: 76), control2: CGPoint(x: 27, y: 71))
            g.addCurve(to: CGPoint(x: 15, y: 46), control1: CGPoint(x: 20, y: 62), control2: CGPoint(x: 15, y: 56))
            g.addCurve(to: CGPoint(x: 50, y: 18), control1: CGPoint(x: 15, y: 29), control2: CGPoint(x: 29, y: 18))
            g.fillPath()
            g.setBlendMode(.clear)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            g.setLineWidth(template ? 8.3 : 6.7)
            g.move(to: CGPoint(x: 34, y: 36))
            g.addLine(to: CGPoint(x: 45, y: 46))
            g.addLine(to: CGPoint(x: 34, y: 56))
            g.move(to: CGPoint(x: 55, y: 56))
            g.addLine(to: CGPoint(x: 67, y: 56))
            g.strokePath()
            g.endTransparencyLayer()
            return true
        }
        image.isTemplate = template
        return image
    }
}
