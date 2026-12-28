import SwiftUI

struct Devices: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Canvas { ctx, _ in
            let ink = Color(red: 0.075, green: 0.23, blue: 0.215)
            let mint = Color(red: 0.63, green: 0.94, blue: 0.81)
            let jade = Color(red: 0.01, green: 0.62, blue: 0.44)
            let light = Color(red: 0.88, green: 0.98, blue: 0.94)
            let faint = scheme == .light ? ink.opacity(0.10) : mint.opacity(0.18)
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: Color, _ stroke: CGFloat = 0) {
                let p = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
                ctx.fill(p, with: .color(color))
                if stroke > 0 { ctx.stroke(p, with: .color(ink), lineWidth: stroke) }
            }
            func line(_ points: [(CGFloat, CGFloat)], _ color: Color, _ width: CGFloat) {
                var p = Path()
                for (i, pt) in points.enumerated() {
                    let v = CGPoint(x: pt.0, y: pt.1)
                    if i == 0 { p.move(to: v) } else { p.addLine(to: v) }
                }
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func sparkle(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ color: Color) {
                var p = Path()
                p.move(to: CGPoint(x:x, y:y-s))
                p.addQuadCurve(to: CGPoint(x:x+s, y:y), control: CGPoint(x:x+1, y:y-1))
                p.addQuadCurve(to: CGPoint(x:x, y:y+s), control: CGPoint(x:x+1, y:y+1))
                p.addQuadCurve(to: CGPoint(x:x-s, y:y), control: CGPoint(x:x-1, y:y+1))
                p.addQuadCurve(to: CGPoint(x:x, y:y-s), control: CGPoint(x:x-1, y:y-1))
                ctx.fill(p, with: .color(color))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 28, y: 87, width: 163, height: 11)), with: .color(faint))
            // The Mac and its conversation.
            box(61, 20, 109, 70, 7, ink, 1)
            box(64, 23, 103, 65, 5, light)
            box(104, 22, 23, 4, 2, ink)
            box(76, 35, 40, 17, 7, .white, 1.3)
            box(83, 40, 25, 2.5, 1.25, ink.opacity(0.75))
            box(83, 45, 17, 2.5, 1.25, ink.opacity(0.45))
            box(104, 58, 51, 18, 7, mint, 1.3)
            box(111, 63, 24, 2.5, 1.25, ink.opacity(0.75))
            box(111, 68, 16, 2.5, 1.25, ink.opacity(0.45))
            line([(139,68), (142,71), (148,64)], ink, 1.6)
            box(51, 85, 129, 7, 3.5, mint, 2)
            box(103, 85, 25, 3.5, 1.75, ink)
            // A linked phone and floating speech bubble.
            let initial = ctx.transform
            ctx.translateBy(x: 49, y: 62)
            ctx.rotate(by: .degrees(-9))
            box(-18, -32, 36, 65, 7.5, ink, 1.2)
            box(-15.5, -29.5, 31, 60, 5.5, .white)
            box(-6, -28, 12, 3, 1.5, ink)
            box(-6, 26, 12, 1.6, 0.8, ink)
            box(-11, -11, 22, 22, 11, jade)
            line([(-5, 0),(-1.5, 3.6),(5,-4)], .white, 2.5)
            ctx.transform = initial
            ctx.translateBy(x: 166, y: 22)
            ctx.rotate(by: .degrees(8))
            let bubble = Path(roundedRect: CGRect(x: -23, y: -15, width: 46, height: 30), cornerRadius: 13)
            ctx.fill(bubble, with: .color(jade))
            ctx.stroke(bubble, with: .color(ink), lineWidth: 1.8)
            var tail = Path()
            tail.move(to: CGPoint(x: -12, y: 14))
            tail.addLine(to: CGPoint(x: -13, y: 21))
            tail.addLine(to: CGPoint(x: -3, y: 14))
            ctx.fill(tail, with: .color(jade))
            ctx.stroke(tail, with: .color(ink), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            for x in [-10, 0, 10] { box(CGFloat(x) - 2.5, -2.5, 5, 5, 2.5, .white) }
            ctx.transform = initial
            sparkle(39, 14, 8, jade)
            sparkle(19, 28, 4, jade.opacity(0.6))
            sparkle(193, 64, 7, jade)
            box(183, 47, 4, 4, 2, jade.opacity(0.5))
            box(13, 69, 5, 5, 2.5, jade.opacity(0.45))
        }
        .frame(width: 210, height: 104)
        .accessibilityHidden(true)
    }
}
