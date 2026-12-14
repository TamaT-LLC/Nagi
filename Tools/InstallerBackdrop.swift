import SwiftUI

@main
struct InstallerBackdrop {
    @MainActor
    static func main() throws {
        let theme = Palette.bay
        let art = ZStack {
            Landscape(palette: theme)
            VStack(spacing: 9) {
                Text("Nagi").font(.system(size: 38, weight: .semibold, design: .rounded))
                Text("Nagi を「アプリケーション」にドラッグ").font(.system(size: 14, weight: .medium))
            }.position(x: 340, y: 73)
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.white.opacity(0.62))
                .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.88), lineWidth: 1))
                .frame(width: 478, height: 168).position(x: 340, y: 213)
            Image(systemName: "arrow.right").font(.system(size: 26, weight: .medium))
                .position(x: 340, y: 200)
        }.foregroundStyle(theme.ink).frame(width: 680, height: 424).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: art)
        renderer.isOpaque = true
        for scale in 1...2 {
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage,
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let path = CommandLine.arguments[1] + (scale == 1 ? "/Nagi.png" : "/Nagi@2x.png")
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}
