import IdentixiaFaceKit
import SwiftUI

/// A workspace tab.
public enum IdentixiaFeature: String, CaseIterable, Identifiable {
    case detect, tracker, quality, attributes, age, verify, identity, liveness, active, developer, license, settings
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .detect: "Face Detection"
        case .tracker: "Tracker"
        case .quality: "Quality"
        case .attributes: "Attributes & Age"
        case .age: "Age Verification"
        case .verify: "1:1 Verification"
        case .identity: "1:N Identity"
        case .liveness: "Liveness"
        case .active: "Active Liveness"
        case .developer: "Developer"
        case .license: "License"
        case .settings: "Settings"
        }
    }

    public var icon: String {
        switch self {
        case .detect: "viewfinder"
        case .tracker: "dot.viewfinder"
        case .quality: "wand.and.stars"
        case .attributes: "person.text.rectangle"
        case .age: "checkmark.seal"
        case .verify: "person.2"
        case .identity: "person.3"
        case .liveness: "checkmark.shield"
        case .active: "faceid"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .license: "key"
        case .settings: "gearshape"
        }
    }

    /// True when the product's operations support this tab.
    public func available(_ e: FaceEngine) -> Bool {
        switch self {
        case .detect: e.allows("detectFaces")
        case .tracker: e.allows("startSession") && e.allows("submitFrame")
        case .quality: e.allows("assessFaceQuality")
        case .attributes: e.allows("getFaceAttributes") || e.allows("estimateAge")
        case .age: e.allows("estimateAge")
        case .verify: e.allows("verifyFace") || e.allows("compareFaces")
        case .identity: e.isRemote || e.has("enrollFace") ? e.allows("enrollFace") && (e.allows("identifyFace") || e.allows("searchFaces"))
                                                          : e.allows("extractFaceTemplate") && e.allows("compareFaces")
        case .liveness: e.allows("detectPresentationAttack") || e.allows("detectDeepfake") || e.allows("assessLiveness")
        case .active: e.allows("estimateHeadPose") && (e.allows("detectPresentationAttack") || e.allows("startLivenessChallenge"))
        case .developer, .settings: true
        case .license: e.has("getLicenseStatus")
        }
    }

    /// The tabs of each edition, in order. The full edition offers every tab.
    public static func tabs(for edition: String) -> [IdentixiaFeature] {
        let tools: [IdentixiaFeature] = [.developer, .license, .settings]
        switch edition {
        case "recognition": return [.identity, .verify, .tracker, .attributes, .age, .quality, .detect] + tools
        case "liveness": return [.active, .liveness, .quality, .detect] + tools
        default: return allCases
        }
    }
}

final class Navigation: ObservableObject {
    @Published var tab: IdentixiaFeature
    @Published var opened: Set<IdentixiaFeature>
    #if os(iOS)
    @Published var root: RootTab = .home
    @Published var path: [IdentixiaFeature] = []
    #endif
    init(_ first: IdentixiaFeature) { tab = first; opened = [first] }

    func show(_ feature: IdentixiaFeature) {
        opened.insert(feature)
        #if os(iOS)
        if feature.isTool { root = .tool(feature) } else { root = .home; path = [feature] }
        #endif
        tab = feature
    }

    #if os(iOS)
    /// Keeps `tab` on the screen in front after the tab bar or a back swipe changes it.
    func sync() {
        let front: IdentixiaFeature? = switch root {
        case .tool(let tool): tool
        case .home: path.last
        }
        if let front, front != tab { tab = front }
    }
    #endif
}

/// The Identixia evaluation workspace: the edition's tabs that the product's operations allow.
public struct IdentixiaWorkspace: View {
    @ObservedObject private var engine = FaceEngine.shared
    @StateObject private var navigation: Navigation
    private let requested: [IdentixiaFeature]
    private var features: [IdentixiaFeature] { requested.filter { $0.available(engine) } }

    public init(features: [IdentixiaFeature]? = nil) {
        let requested = features ?? IdentixiaFeature.tabs(for: FaceEngine.shared.edition)
        self.requested = requested
        let available = requested.filter { $0.available(FaceEngine.shared) }
        _navigation = StateObject(wrappedValue: Navigation(available.first ?? .settings))
    }

    @State private var splash = true
    @State private var loadProgress = 0.08
    @State private var loadMessage = "Starting Identixia…"
    @State private var loadError: String?

    public var body: some View {
        ZStack {
            content
                .environmentObject(navigation)
                .tint(IdentixiaTheme.brand)
                .opacity(splash ? 0 : 1)
            if splash { IdentixiaSplash(progress: loadProgress, message: loadMessage, error: loadError) }
        }
        .task {
            do {
                try await engine.prepare { value, text in
                    Task { @MainActor in loadProgress = value; loadMessage = text }
                }
                _ = try? await engine.call("getLicenseStatus")
                withAnimation(.easeOut(duration: 0.35)) { splash = false }
            } catch {
                loadError = error.localizedDescription
                loadMessage = "The models could not load"
            }
        }
    }

    private var platformLabel: String {
        let c = engine.configuration
        if c.isDesktop { return "macOS · on this Mac" }
        return (c.platform == "ios" ? "iOS" : c.platform.capitalized) + " · on device"
    }

    // MARK: Layout

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        NavigationSplitView {
            List(features, selection: Binding(get: { navigation.tab }, set: { if let f = $0 { navigation.show(f) } })) { feature in
                Label(feature.title, systemImage: feature.icon).tag(feature)
            }
            .safeAreaInset(edge: .top) {
                IdentixiaTheme.logo().resizable().scaledToFit().frame(height: 24).padding(.horizontal, 18).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom) { LicensePill(engine: engine, dark: false).padding(14).frame(maxWidth: .infinity, alignment: .leading) }
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(navigation.tab.title).font(.system(size: 28, weight: .bold)).foregroundStyle(.white)
                    Text("\(engine.name) · \(platformLabel)").font(.subheadline).foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(IdentixiaTheme.nightGradient)
                pages(padding: 28)
            }
            .background(IdentixiaTheme.canvas)
        }
        #else
        MobileShell(features: features) { feature in screen(feature, visible: true) }
        #endif
    }

    #if os(macOS)
    /// Every opened tab stays alive; only the selected one is shown.
    private func pages(padding: CGFloat) -> some View {
        ZStack {
            ForEach(features) { feature in
                if navigation.opened.contains(feature) {
                    ScrollView {
                        screen(feature, visible: navigation.tab == feature)
                            .frame(maxWidth: 980)
                            .padding(.horizontal, padding).padding(.vertical, 18)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .opacity(navigation.tab == feature ? 1 : 0)
                    .allowsHitTesting(navigation.tab == feature)
                    .accessibilityHidden(navigation.tab != feature)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
    #endif

    @ViewBuilder
    private func screen(_ feature: IdentixiaFeature, visible: Bool) -> some View {
        let openSettings = { navigation.show(.settings) }
        switch feature {
        case .detect: DetectView()
        case .tracker: TrackerView(visible: visible)
        case .quality: QualityView(openSettings: openSettings)
        case .attributes: AttributesView(openSettings: openSettings)
        case .age: AgeVerificationView()
        case .verify: VerifyView()
        case .identity: IdentityView(visible: visible)
        case .liveness: LivenessView()
        case .active: ActiveLivenessView(visible: visible)
        case .developer: DeveloperView()
        case .license: LicenseView()
        case .settings: SettingsView()
        }
    }
}

struct LicensePill: View {
    @ObservedObject var engine: FaceEngine
    let dark: Bool
    var body: some View {
        let s = engine.license
        let ok = engine.isLicensed
        let expiry = text(s["expiry"])
        let until = expiry.map { $0 == "PERPETUAL" ? "Perpetual" : "Until \($0)" }
        let label = s.isEmpty ? "Checking license" : ok ? (until ?? "Licensed") : text(s["reason"]) == "expired" ? "License expired" : "Not activated"
        let color = s.isEmpty ? IdentixiaTheme.inkFaint : ok ? IdentixiaTheme.pass : IdentixiaTheme.warn
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(dark ? .white : IdentixiaTheme.ink)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(dark ? Color.white.opacity(0.12) : color.opacity(0.1), in: Capsule())
        .layoutPriority(-1)
    }
}

/// Startup splash: brand mark, progress, and the model load that runs before the first screen.
struct IdentixiaSplash: View {
    let progress: Double
    let message: String
    let error: String?
    var body: some View {
        ZStack {
            IdentixiaTheme.nightGradient.ignoresSafeArea()
            Circle().fill(IdentixiaTheme.cyan.opacity(0.18)).frame(width: 280, height: 280).blur(radius: 40).offset(x: 120, y: -180)
            Circle().fill(Color(hex: 0x0036F0).opacity(0.28)).frame(width: 220, height: 220).blur(radius: 36).offset(x: -140, y: 210)
            VStack(spacing: 22) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 1).frame(width: 108, height: 108)
                    Circle().fill(IdentixiaTheme.markGradient).frame(width: 78, height: 78)
                    Image(systemName: "faceid").font(.system(size: 34, weight: .medium)).foregroundStyle(.white)
                }
                IdentixiaTheme.logo(onDark: true).resizable().scaledToFit().frame(height: 28)
                Text("Private face intelligence").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.72))
                VStack(spacing: 10) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule().fill(IdentixiaTheme.markGradient).frame(width: max(12, geo.size.width * min(1, max(0, progress))))
                        }
                    }
                    .frame(height: 8)
                    Text(error ?? message).font(.system(size: 13, weight: .semibold)).foregroundStyle(error == nil ? Color.white.opacity(0.8) : IdentixiaTheme.warn)
                }
                .frame(maxWidth: 280)
            }
            .padding(32)
        }
    }
}

/// The app scene for Identixia products: the workspace in a window sized for each platform.
public struct IdentixiaScene: Scene {
    public init() {}
    public var body: some Scene {
        #if os(macOS)
        WindowGroup { IdentixiaWorkspace().frame(minWidth: 860, minHeight: 640) }
            .defaultSize(width: 1180, height: 860)
        #else
        WindowGroup { IdentixiaWorkspace() }
        #endif
    }
}
