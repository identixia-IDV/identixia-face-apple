#if os(iOS)
import IdentixiaFaceKit
import SwiftUI
import UIKit

/// How the home screen groups the features.
enum FeatureGroup: String, CaseIterable, Identifiable {
    case liveness, recognition, analysis
    var id: String { rawValue }

    var title: String {
        switch self {
        case .liveness: "Liveness"
        case .recognition: "Recognition"
        case .analysis: "Face analysis"
        }
    }

    var caption: String {
        switch self {
        case .liveness: "Prove a real person is present"
        case .recognition: "Match and identify people"
        case .analysis: "Read every face in a photo"
        }
    }

    var colors: [Color] {
        switch self {
        case .liveness: [Color(hex: 0x0EA371), Color(hex: 0x00C2C7)]
        case .recognition: [Color(hex: 0x6A3DF0), Color(hex: 0x3D7BFF)]
        case .analysis: [Color(hex: 0x0036F0), Color(hex: 0x00B8F0)]
        }
    }
}

extension IdentixiaFeature {
    var subtitle: String {
        switch self {
        case .detect: "Boxes, landmarks, and head pose"
        case .tracker: "Live camera tracking with IDs"
        case .quality: "Grade photos for enrollment"
        case .attributes: "Age, gender, glasses, and more"
        case .age: "Check a minimum age"
        case .verify: "Is this the same person?"
        case .identity: "Find a person in your gallery"
        case .liveness: "Spot photos, screens, and masks"
        case .active: "Guided selfie with head turns"
        case .developer: "Send any request"
        case .license: "Status and activation"
        case .settings: "Thresholds and fields"
        }
    }

    var group: FeatureGroup? {
        switch self {
        case .detect, .tracker, .quality, .attributes, .age: .analysis
        case .verify, .identity: .recognition
        case .liveness, .active: .liveness
        case .developer, .license, .settings: nil
        }
    }

    var isTool: Bool { group == nil }

    var tabIcon: String {
        switch self {
        case .developer: "curlybraces"
        case .license: "key.fill"
        case .settings: "gearshape.fill"
        default: icon
        }
    }
}

enum RootTab: Hashable {
    case home
    case tool(IdentixiaFeature)
}

/// The phone layout: a home screen of features, tools in the tab bar, and each feature on its own page.
struct MobileShell<Screen: View>: View {
    let features: [IdentixiaFeature]
    @ViewBuilder let screen: (IdentixiaFeature) -> Screen
    @EnvironmentObject private var navigation: Navigation

    private var tools: [IdentixiaFeature] { features.filter(\.isTool) }

    var body: some View {
        TabView(selection: $navigation.root) {
            NavigationStack(path: $navigation.path) {
                MobileHome(features: features.filter { !$0.isTool })
                    .navigationDestination(for: IdentixiaFeature.self) { feature in
                        FeaturePage(feature: feature) { screen(feature) }
                    }
            }
            .tabItem { Label("Home", systemImage: "house.fill") }
            .tag(RootTab.home)

            ForEach(tools) { tool in
                NavigationStack {
                    FeaturePage(feature: tool, hidesTabBar: false) { screen(tool) }
                }
                .tabItem { Label(tool.title, systemImage: tool.tabIcon) }
                .tag(RootTab.tool(tool))
            }
        }
        .onChange(of: navigation.root) { _ in navigation.sync() }
        .onChange(of: navigation.path) { _ in navigation.sync() }
    }
}

/// One feature, full screen, with a large title.
struct FeaturePage<Content: View>: View {
    let feature: IdentixiaFeature
    var hidesTabBar = true
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(IdentixiaTheme.canvas.ignoresSafeArea())
        .navigationTitle(feature.title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(hidesTabBar ? .hidden : .visible, for: .tabBar)
    }
}

// MARK: - Home

struct MobileHome: View {
    let features: [IdentixiaFeature]
    @ObservedObject private var engine = FaceEngine.shared
    @EnvironmentObject private var navigation: Navigation

    private var groups: [FeatureGroup] {
        let order: [FeatureGroup] = switch engine.edition {
        case "recognition": [.recognition, .analysis, .liveness]
        case "liveness": [.liveness, .analysis, .recognition]
        default: [.liveness, .recognition, .analysis]
        }
        return order.filter { group in features.contains { $0.group == group } }
    }

    private var featured: IdentixiaFeature? {
        let preferred: [IdentixiaFeature] = engine.edition == "recognition" ? [.identity, .verify, .detect] : [.active, .verify, .identity, .liveness, .detect]
        return preferred.first(where: features.contains) ?? features.first
    }

    private var title: String {
        let name = engine.name
        return name.hasPrefix("Identixia ") ? String(name.dropFirst(10)) : name
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero
                ForEach(groups) { group in section(group) }
                footer
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(IdentixiaTheme.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background(IdentixiaTheme.night.ignoresSafeArea(edges: .top)) }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                IdentixiaTheme.logo(onDark: true).resizable().scaledToFit().frame(width: 108, height: 24)
                Spacer()
                LicensePill(engine: engine, dark: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
                Text(engine.isRemote ? "Faces found on this phone, checked by your server" : "Private face intelligence, on this iPhone")
                    .font(.system(size: 15)).foregroundStyle(.white.opacity(0.72))
            }
            if let featured { featuredCard(featured) }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                IdentixiaTheme.nightGradient
                Circle().fill(IdentixiaTheme.cyan.opacity(0.22)).frame(width: 260).blur(radius: 60).offset(x: 150, y: -160)
                Circle().fill(Color(hex: 0x3D5BFF).opacity(0.35)).frame(width: 220).blur(radius: 60).offset(x: -150, y: -10)
            }
            .clipShape(UnevenRoundedCorners(bottom: 32))
            .padding(.top, -600)
        }
    }

    private func featuredCard(_ feature: IdentixiaFeature) -> some View {
        Button { open(feature) } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(.white).frame(width: 52, height: 52)
                    Image(systemName: feature.icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(IdentixiaTheme.markGradient)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(feature == .active ? "Start a liveness check" : feature.title).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    Text(feature.subtitle).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.right").font(.system(size: 15, weight: .bold)).foregroundStyle(IdentixiaTheme.night)
                    .frame(width: 34, height: 34).background(IdentixiaTheme.cyan, in: Circle())
            }
            .padding(14)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.18)))
        }
        .buttonStyle(PressStyle())
    }

    private func section(_ group: FeatureGroup) -> some View {
        let items = features.filter { $0.group == group }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(.system(size: 22, weight: .bold)).foregroundStyle(IdentixiaTheme.ink)
                Text(group.caption).font(.system(size: 14)).foregroundStyle(IdentixiaTheme.inkSoft)
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                    GridRow {
                        tile(items[i], group)
                        if i + 1 < items.count { tile(items[i + 1], group) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func tile(_ feature: IdentixiaFeature, _ group: FeatureGroup) -> some View {
        Button { open(feature) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: feature.icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: group.colors, startPoint: .bottomLeading, endPoint: .topTrailing),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Spacer(minLength: 14)
                Text(feature.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Text(feature.subtitle).font(.system(size: 13)).foregroundStyle(IdentixiaTheme.inkSoft)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading).padding(.top, 3)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
            .background(IdentixiaTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: IdentixiaTheme.ink.opacity(0.06), radius: 16, x: 0, y: 8)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint(feature.subtitle)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill").foregroundStyle(IdentixiaTheme.pass)
            Text(engine.isRemote ? "Photos go only to the server set in Settings." : "Photos never leave this device.")
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(IdentixiaTheme.inkSoft)
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    private func open(_ feature: IdentixiaFeature) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        navigation.show(feature)
    }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A rectangle with only its bottom corners rounded.
struct UnevenRoundedCorners: Shape {
    var bottom: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.bottomLeft, .bottomRight],
                          cornerRadii: CGSize(width: bottom, height: bottom)).cgPath)
    }
}
#endif
