import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(
            red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255)
    }
}

extension Palette {
    var accent: Color { Color(hex: [0x81e5d5, 0xc6b5ff, 0xffc09f, 0xc5e394][rawValue]) }
    var rail: Color { Color(hex: [0x173c46, 0x342e50, 0x553338, 0x263e35][rawValue]) }
    var ink: Color { Color(hex: [0x164350, 0x393454, 0x6d3e37, 0x2e4c42][rawValue]) }
    var sky: [Color] {
        let sets = [
            [0x91cbd8, 0xd2ebe9, 0xffefd6, 0x94ced3, 0x438a9f],
            [0x9698d7, 0xd9cfee, 0xffdfcb, 0xb5abd9, 0x6c71ac],
            [0xf2ad98, 0xffdac1, 0xffedcc, 0xe4b09e, 0xb67071],
            [0x9dc9b1, 0xd1e5c7, 0xffefd1, 0x92c0a5, 0x558a80],
        ]
        return sets[rawValue].map(Color.init(hex:))
    }
}

/// 山と湖をウインドウの縦横比に合わせて描く。
struct Landscape: View, Equatable {
    var palette: Palette

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let ink = palette.ink
            let sky = palette.sky
            let frame = CGRect(origin: .zero, size: size)
            let lake = h * 0.756
            context.fill(
                Path(frame),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: sky[0], location: 0), .init(color: sky[1], location: 0.42),
                        .init(color: sky[2], location: 0.755), .init(color: sky[3], location: 0.84),
                        .init(color: sky[4], location: 1),
                    ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            let sun = CGPoint(x: w * 0.73, y: h * 0.656)
            let radius = min(w, h) * 0.045
            context.fill(
                Path(frame),
                with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.84), .white.opacity(0)]),
                    center: sun, startRadius: 0, endRadius: radius * 5))
            context.fill(
                Path(
                    ellipseIn: CGRect(x: sun.x - radius, y: sun.y - radius, width: 2 * radius, height: 2 * radius)),
                with: .color(.white.opacity(0.9)))

            func ridge(_ heights: [CGFloat], base: CGFloat, shade: Double, phase: Double) {
                let step = w / CGFloat(heights.count - 1)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: base * h))
                for n in 0...420 {
                    let x = CGFloat(n) * w / 420
                    let i = min(Int(x / step), heights.count - 2)
                    let d = (x / step - CGFloat(i))
                    let mix = d * d * (3 - 2 * d)
                    let noise = sin(x * 0.07 + phase) * 1.2 + cos(x * 0.17 + phase) * 0.5 + sin(x * 0.51) * 0.4
                    let y = (heights[i] * (1 - mix) + heights[i + 1] * mix) * h + noise
                    path.addLine(to: CGPoint(x: x, y: min(base * h, y)))
                }
                path.addLine(to: CGPoint(x: w, y: base * h))
                path.closeSubpath()
                context.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [ink.opacity(shade), ink.opacity(shade * 0.68)]),
                        startPoint: CGPoint(x: 0, y: h * (heights.min() ?? 0.6)),
                        endPoint: CGPoint(x: 0, y: base * h)))
            }
            ridge(
                [0.60, 0.64, 0.61, 0.67, 0.65, 0.69, 0.68, 0.715, 0.74, 0.70, 0.67, 0.63, 0.64], base: 0.756,
                shade: 0.25, phase: 0)
            ridge(
                [0.56, 0.61, 0.62, 0.675, 0.66, 0.69, 0.714, 0.73, 0.765, 0.78, 0.71, 0.69, 0.64], base: 0.765,
                shade: 0.38, phase: 4)
            ridge(
                [0.635, 0.66, 0.71, 0.73, 0.757, 0.773, 0.80, 0.81, 0.76, 0.733, 0.675, 0.665, 0.617], base: 0.788,
                shade: 0.53, phase: 9)
            for i in 0..<155 {
                let v = CGFloat(i) / 155
                let x = (0.5 + 0.5 * sin(Double(i) * 147.421)) * w
                let y = lake + (h - lake) * v
                let width = (0.012 + 0.057 * v) * w
                let rect = CGRect(x: x - width / 2, y: y, width: width, height: 0.55 + v)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(.white.opacity(i % 3 == 0 ? 0.34 : 0.16)))
            }
            for i in 0..<42 {
                let v = Double(i) / 42
                let width = radius * (1.2 - v) * (0.9 + 0.65 * sin(Double(i) * 2.4))
                let x = sun.x + radius * sin(Double(i) * 4.57) * v
                let rect = CGRect(x: x - width / 2, y: lake + v * (h - lake) * 0.88, width: width, height: 1 + v)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1), with: .color(.white.opacity(0.7 - 0.52 * v)))
            }
            ridge(
                [0.72, 0.73, 0.778, 0.79, 0.82, 0.825, 0.86, 0.88, 0.9, 0.92, 0.93, 0.94], base: 0.834,
                shade: 0.81, phase: 3)
            ridge([1, 1, 1, 1, 1, 1, 1, 0.94, 0.85, 0.81, 0.775, 0.75], base: 0.866, shade: 0.85, phase: 14)
            for (x, y, s) in [(0.205, 0.31, 0.8), (0.237, 0.292, 1.0), (0.266, 0.325, 0.64)] {
                var line = Path()
                let point = CGPoint(x: w * x, y: h * y)
                line.move(to: CGPoint(x: point.x - 9 * s, y: point.y - 4 * s))
                line.addQuadCurve(to: point, control: CGPoint(x: point.x - 4 * s, y: point.y - 4 * s))
                line.addQuadCurve(
                    to: CGPoint(x: point.x + 9 * s, y: point.y - 5 * s),
                    control: CGPoint(x: point.x + 3 * s, y: point.y - 5 * s))
                context.stroke(
                    line, with: .color(ink.opacity(0.63)), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
            }
        }
        .drawingGroup()
        .accessibilityHidden(true)
    }
}
