import AppKit
import SwiftUI
import UsageCore

enum AppImages {
    /// Packaged apps keep the SwiftPM bundle in Contents/Resources.
    static let providers: Bundle = {
        if let url = Bundle.main.url(forResource: "AIUsage_AIUsage", withExtension: "bundle"),
           let bundle = Bundle(url: url) { return bundle }
        return .module
    }()

    static let claude = providerImage("claude")
    static let codexLight = providerImage("codex-light")
    static let codexDark = providerImage("codex-dark")

    private static func providerImage(_ name: String) -> NSImage {
        guard let url = providers.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            fatalError("Missing bundled provider logo: \(name)")
        }
        return image
    }

    /// The menu bar icon from design/menu-bar-icon.svg (24 x 24 units), drawn at 18 pt.
    /// A template image, so macOS tints it for Light and Dark menu bars.
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: 0.75, y: 0.75)
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            // Arc "M5.6 18.4A9 9 0 1 1 18.4 18.4": radius 9 through both end points, center above the chord.
            let center = CGPoint(x: 12, y: 18.4 - (81 - 6.4 * 6.4).squareRoot())
            let start = atan2(18.4 - center.y, 5.6 - center.x)
            let end = atan2(18.4 - center.y, 18.4 - center.x) + 2 * .pi
            context.addArc(center: center, radius: 9, startAngle: start, endAngle: end, clockwise: false)
            context.setLineWidth(2.4)
            context.setLineCap(.round)
            context.strokePath()
            // Spark, same path as the SVG.
            context.move(to: CGPoint(x: 12, y: 7.6))
            context.addCurve(to: CGPoint(x: 16.4, y: 12), control1: CGPoint(x: 12.5, y: 10.6), control2: CGPoint(x: 13.4, y: 11.5))
            context.addCurve(to: CGPoint(x: 12, y: 16.4), control1: CGPoint(x: 13.4, y: 12.5), control2: CGPoint(x: 12.5, y: 13.4))
            context.addCurve(to: CGPoint(x: 7.6, y: 12), control1: CGPoint(x: 11.5, y: 13.4), control2: CGPoint(x: 10.6, y: 12.5))
            context.addCurve(to: CGPoint(x: 12, y: 7.6), control1: CGPoint(x: 10.6, y: 11.5), control2: CGPoint(x: 11.5, y: 10.6))
            context.closePath()
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

struct AppIcon: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            Capsule().fill(Palette.claude).frame(width: 7, height: 14)
            Capsule().fill(Palette.codex).frame(width: 7, height: 22)
        }
        .frame(width: 36, height: 36)
        .background(
            LinearGradient(colors: [Color(red: 0.13, green: 0.22, blue: 0.23), Color(red: 0.06, green: 0.12, blue: 0.13)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
        .accessibilityHidden(true)
    }
}

struct ProviderIcon: View {
    let provider: ProviderID
    var size: CGFloat = 30
    @Environment(\.colorScheme) private var colorScheme

    private var image: NSImage {
        provider == .claude ? AppImages.claude : (colorScheme == .dark ? AppImages.codexDark : AppImages.codexLight)
    }

    var body: some View {
        Group {
            if provider == .claude {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: size * 0.65, height: size * 0.65)
                    .frame(width: size, height: size)
                    .background(Palette.claude.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.3))
            } else {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: size, height: size)
            }
        }.accessibilityHidden(true)
    }
}
