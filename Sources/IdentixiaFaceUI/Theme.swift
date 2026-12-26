import IdentixiaFaceKit
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The Identixia design tokens, shared with every Identixia UI kit (packages/brand/tokens.json).
public enum IdentixiaTheme {
    public static let brand = Color(hex: 0x0B3FC4)
    public static let brandDeep = Color(hex: 0x072A8C)
    public static let cyan = Color(hex: 0x00D4FF)
    public static let night = Color(hex: 0x06143A)
    public static let night2 = Color(hex: 0x0A2E8C)
    public static let ink = Color(hex: 0x0B1B3A)
    public static let inkSoft = Color(hex: 0x4A5B78)
    public static let inkFaint = Color(hex: 0x8592AA)
    public static let canvas = Color(hex: 0xF3F6FC)
    public static let surface = Color.white
    public static let surfaceAlt = Color(hex: 0xF7F9FE)
    public static let line = Color(hex: 0xE1E7F2)
    public static let pass = Color(hex: 0x0E9F6E)
    public static let passBackground = Color(hex: 0xE8F8F1)
    public static let fail = Color(hex: 0xE5484D)
    public static let failBackground = Color(hex: 0xFDEDEE)
    public static let warn = Color(hex: 0xD9822B)
    public static let warnBackground = Color(hex: 0xFFF4E5)
    public static let faces: [Color] = [0x0B5BF0, 0xF06B2C, 0x0E9F6E, 0xB348E0, 0xE0A800, 0x00B3D6, 0xE5484D, 0x5B6B7F].map { Color(hex: $0) }

    public static let gradient = LinearGradient(colors: [Color(hex: 0x0036F0), Color(hex: 0x00B8F0)], startPoint: .leading, endPoint: .trailing)
    public static let markGradient = LinearGradient(colors: [Color(hex: 0x0036F0), Color(hex: 0x00E5FF)], startPoint: .bottomLeading, endPoint: .topTrailing)
    public static let nightGradient = LinearGradient(colors: [night, Color(hex: 0x0A2466), night2], startPoint: .topLeading, endPoint: .bottomTrailing)

    public static func faceColor(_ index: Int) -> Color { faces[index % faces.count] }

    /// The Identixia wordmark: `logo` on light backgrounds, `logo-white` on dark ones.
    public static func logo(onDark: Bool = false) -> Image { bundled(onDark ? "logo-white" : "logo") }
    /// The X mark used for app icons and favicons.
    public static var mark: Image { bundled("mark") }

    private static func bundled(_ name: String) -> Image {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
              let data = try? Data(contentsOf: url), let image = ImageCodec.decode(data) else { return Image(systemName: "person.crop.square") }
        return Image(decorative: image, scale: 2)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

// MARK: - Surfaces and buttons

extension View {
    /// A white card with a soft shadow.
    func card(padding: CGFloat = 18, radius: CGFloat = 20) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(IdentixiaTheme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            #if os(macOS)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(IdentixiaTheme.line.opacity(0.7), lineWidth: 1))
            #endif
            .shadow(color: IdentixiaTheme.ink.opacity(0.05), radius: 14, x: 0, y: 6)
    }

    /// Text typed exactly: ids, keys, and JSON.
    func plainInput() -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.never)
        #else
        autocorrectionDisabled()
        #endif
    }

    func nameInput() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.words)
        #else
        self
        #endif
    }

    func urlInput() -> some View {
        #if os(iOS)
        plainInput().keyboardType(.URL)
        #else
        plainInput()
        #endif
    }

    func fieldStyle() -> some View {
        self.textFieldStyle(.plain)
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(IdentixiaTheme.line))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(IdentixiaTheme.gradient.opacity(enabled ? 1 : 0.35), in: Capsule())
            .shadow(color: IdentixiaTheme.brand.opacity(enabled ? 0.28 : 0), radius: 12, x: 0, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(IdentixiaTheme.brand)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(IdentixiaTheme.brand.opacity(configuration.isPressed ? 0.14 : 0.08), in: Capsule())
            .opacity(enabled ? 1 : 0.45)
    }
}

struct ChipButtonStyle: ButtonStyle {
    var tint = IdentixiaTheme.brand
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(tint.opacity(configuration.isPressed ? 0.16 : 0.09), in: Capsule())
    }
}

func copyToClipboard(_ text: String) {
    #if os(iOS)
    UIPasteboard.general.string = text
    #else
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}
