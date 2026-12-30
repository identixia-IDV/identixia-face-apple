import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

extension LivenessChallenge {
    /// A readable name for a challenge.
    var title: String {
        switch self {
        case .turn(let t): t == .left ? "Turn left" : "Turn right"
        case .look(let up): up ? "Look up" : "Look down"
        case .circle: "Head circle"
        case .blink: "Blink"
        case .smile: "Smile"
        case .openMouth: "Open mouth"
        }
    }
}

/// The on-screen oval and the view it sits in; the capture loop maps it into each camera frame.
final class OvalGeometry {
    var view = CGSize.zero
    var oval = CGRect.zero

    /// The oval in the coordinates of a frame shown with aspect-fill scaling. The selfie mirror does not move a centred oval.
    func guide(frame: CGSize) -> OvalGuide? {
        guard view.width > 0, oval.width > 0, frame.width > 0, frame.height > 0 else { return nil }
        let scale = max(view.width / frame.width, view.height / frame.height)
        let left = (view.width - frame.width * scale) / 2
        let top = (view.height - frame.height * scale) / 2
        return OvalGuide(centerX: 1 - (oval.midX - left) / scale / frame.width, centerY: (oval.midY - top) / scale / frame.height,
                         radiusX: oval.width / 2 / scale / frame.width, radiusY: oval.height / 2 / scale / frame.height)
    }

    /// The oval for a view size: a face-shaped 0.75 aspect ratio on any screen.
    static func oval(in size: CGSize) -> CGRect {
        let height = min(size.height * 0.72, size.width * 0.82 / 0.75)
        let width = height * 0.75
        return CGRect(x: (size.width - width) / 2, y: size.height * 0.08, width: width, height: height)
    }
}

/// An arc of an ellipse that starts at the top and runs clockwise, so a progress stroke follows the oval exactly.
struct OvalArc: Shape {
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }

    func path(in rect: CGRect) -> Path {
        var unit = Path()
        unit.addArc(center: .zero, radius: 1, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(1, max(0, progress))), clockwise: false)
        return unit.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: rect.width / 2, y: rect.height / 2))
    }
}

/// Runs the calls a session needs on one frame. A frame without a face gives no faces rather than an error.
private func measure(_ needs: Set<LivenessSignal>, _ frame: FacePhoto) async throws -> [JSON] {
    var responses: [JSON] = []
    for (operation, signals) in Dictionary(grouping: needs, by: \.operation).sorted(by: { $0.key < $1.key }) {
        do {
            responses.append(try await engine.call(operation, ["input": ["media": ["image": frame.requestImage]], "options": ["maxFaces": 2],
                                                               "fields": Array(Set(signals.map(\.field))).sorted()]))
        } catch let error as FaceError where error.code == "no_face" {
            responses.append([:])
        }
    }
    return responses
}

/// A randomized active liveness check: head turns, looking up or down, a head circle, a blink, a smile, and an open
/// mouth, as the product's models allow, with the face held inside the oval and a passive check of several frames.
/// `onFinish` receives every finished session, for apps that send the report to their backend.
public struct ActiveLivenessView: View {
    var visible: Bool
    var onFinish: ((LivenessOutcome) -> Void)?

    @StateObject private var camera = Camera()
    @State private var geometry = OvalGeometry()
    @State private var running = false
    @State private var session: ActiveLivenessSession?
    @State private var prompt: LivenessPrompt = .noFace
    @State private var phase: LivenessPhase = .positioning
    @State private var progress = 0.0
    @State private var actionProgress = 0.0
    @State private var outside = false
    @State private var faceFound = false
    @State private var outcome: LivenessOutcome?
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    public init(visible: Bool = true, onFinish: ((LivenessOutcome) -> Void)? = nil) {
        self.visible = visible
        self.onFinish = onFinish
    }

    private var policy: LivenessPolicy { LivenessPolicy(configuration: engine.configuration, threshold: FaceSettings.liveness) }

    public var body: some View {
        VStack(spacing: 16) {
            #if os(macOS)
            if running {
                capture.frame(height: 620).clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .shadow(color: IdentixiaTheme.night.opacity(0.25), radius: 20, y: 10)
            } else if let outcome {
                result(outcome)
            } else {
                intro
            }
            #else
            if let outcome, !running { result(outcome) } else { intro }
            #endif
        }
        #if os(iOS)
        .fullScreenCover(isPresented: Binding(get: { running }, set: { if !$0 { stop() } })) {
            capture.ignoresSafeArea(edges: [.horizontal, .bottom]).background(IdentixiaTheme.night.ignoresSafeArea())
        }
        #endif
        .onChange(of: visible) { if !$0 { stop() } }
        .onDisappear { stop() }
    }

    // MARK: Intro

    private var intro: some View {
        let signals = engine.livenessSignals, p = policy
        var expressions: [String] = []
        if signals.contains(.eyes) && p.pool.contains("blink") { expressions.append("blink") }
        if signals.contains(.smile) && p.pool.contains("smile") { expressions.append("smile") }
        if signals.contains(.mouth) && p.pool.contains("mouth") { expressions.append("open your mouth") }
        let moves = "turn, tilt, or circle your head" + (expressions.isEmpty ? "" : ", " + expressions.joined(separator: ", "))
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(IdentixiaTheme.markGradient).frame(width: 56, height: 56)
                    LivenessGlyph(challenge: .smile, color: .white).frame(width: 30, height: 30)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Liveness check").font(.system(size: 22, weight: .bold)).foregroundStyle(IdentixiaTheme.ink)
                    Text("Proves a real person is in front of the camera.").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                step("1", "Fit your face in the oval", "Good light, face uncovered, no one else in view.")
                step("2", "Follow \(p.actions) random instructions", "You may be asked to \(moves). Each one is different.")
                step("3", "Get your result", "Takes about fifteen seconds.")
            }
            if let error { VerdictView(kind: .warn, title: "Camera unavailable", detail: error, big: nil) }
            PrimaryButton(title: "Start liveness check", icon: "camera.fill", action: start)
            HStack(spacing: 6) {
                Image(systemName: "lock.shield").font(.caption)
                Text(engine.isRemote ? "Frames are sent to your Identixia server and are not stored." : "Frames are processed on this device and are not stored.").font(.caption)
            }
            .foregroundStyle(IdentixiaTheme.inkFaint)
        }
        .card(padding: 22, radius: 24)
    }

    private func step(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(.system(size: 13, weight: .bold)).foregroundStyle(IdentixiaTheme.brand)
                .frame(width: 26, height: 26).background(IdentixiaTheme.brand.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink)
                Text(detail).font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Capture

    private var current: LivenessChallenge? {
        if case .challenge(_, let c, true) = phase { return c }
        return nil
    }

    private var checking: Bool { phase == .checking || prompt == .checking }
    private var warning: Bool { outside || prompt == .multipleFaces || prompt == .keepInOval }

    private var capture: some View {
        GeometryReader { geo in
            let oval = OvalGeometry.oval(in: geo.size)
            ZStack {
                CameraPreview(session: camera.session)
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: geo.size))
                    p.addEllipse(in: oval)
                }
                .fill(IdentixiaTheme.night.opacity(0.78), style: FillStyle(eoFill: true))
                // Track and progress share the oval exactly: same rect, same stroke.
                Path(ellipseIn: oval).stroke(trackColor, lineWidth: 6)
                    .animation(.easeInOut(duration: 0.25), value: trackColor)
                if progress > 0.001 || checking {
                    OvalArc(progress: checking ? 1 : progress)
                        .stroke(checking ? AnyShapeStyle(IdentixiaTheme.pass) : AnyShapeStyle(IdentixiaTheme.markGradient), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .frame(width: oval.width, height: oval.height).position(x: oval.midX, y: oval.midY)
                        .animation(.easeInOut(duration: 0.3), value: progress)
                }
                if let current { Guidance(challenge: current, progress: actionProgress, oval: oval) }
                VStack {
                    HStack {
                        stepChips
                        Spacer()
                        Button { stop() } label: {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 38, height: 38).background(Color.black.opacity(0.4), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel")
                    }
                    Spacer()
                }
                .padding(16)
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        if let current { LivenessGlyph(challenge: current, color: .white).frame(width: 26, height: 26) }
                        if warning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white) }
                        Text(prompt.text).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill((warning ? IdentixiaTheme.warn : current != nil ? IdentixiaTheme.brand : Color.black.opacity(0.5)).opacity(0.92)))
                    .animation(.easeInOut(duration: 0.2), value: prompt)
                    if current != nil {
                        Capsule().fill(Color.white.opacity(0.18)).frame(width: 140, height: 5)
                            .overlay(alignment: .leading) { Capsule().fill(IdentixiaTheme.markGradient).frame(width: 140 * min(1, max(0, actionProgress)), height: 5) }
                    }
                }
                .padding(.horizontal, 28)
                .frame(width: geo.size.width)
                .position(x: geo.size.width / 2, y: oval.maxY + 64)
                IdentixiaTheme.logo(onDark: true).resizable().scaledToFit().frame(height: 18)
                    .position(x: geo.size.width / 2, y: geo.size.height - 34)
            }
            .onAppear { geometry.view = geo.size; geometry.oval = oval }
            .onChange(of: geo.size) { size in geometry.view = size; geometry.oval = OvalGeometry.oval(in: size) }
        }
    }

    private var trackColor: Color {
        if warning { return IdentixiaTheme.warn }
        if checking { return IdentixiaTheme.pass }
        if faceFound && phase != .positioning { return .white.opacity(0.55) }
        return .white.opacity(0.3)
    }

    private var stepChips: some View {
        HStack(spacing: 6) {
            ForEach(Array((session?.challenges ?? []).enumerated()), id: \.offset) { i, challenge in
                let state = chipState(i)
                ZStack {
                    Circle().fill(state == 2 ? IdentixiaTheme.pass : state == 1 ? IdentixiaTheme.brand : Color.white.opacity(0.14))
                    if state == 2 { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white) }
                    else { LivenessGlyph(challenge: challenge, color: state == 1 ? .white : .white.opacity(0.55)).frame(width: 20, height: 20) }
                }
                .frame(width: 34, height: 34)
            }
        }
    }

    /// 0 waiting, 1 current, 2 done.
    private func chipState(_ index: Int) -> Int {
        switch phase {
        case .positioning: return 0
        case .challenge(let current, _, _): return index < current ? 2 : index == current ? 1 : 0
        default: return 2
        }
    }

    // MARK: Result

    private func result(_ outcome: LivenessOutcome) -> some View {
        let (color, icon, title): (Color, String, String) = switch outcome.status {
        case .live: (IdentixiaTheme.pass, "checkmark", "Liveness confirmed")
        case .spoof: (IdentixiaTheme.fail, "xmark", "Liveness not confirmed")
        case .failed: (IdentixiaTheme.warn, "exclamationmark", "Check not completed")
        }
        let report = outcome.report
        let done = list(report["completed"]).count
        let names = list(report["challenges"]).compactMap(text).map(challengeTitle)
        return VStack(spacing: 18) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let selfie = outcome.selfie { selfie.image.resizable().scaledToFill() } else { IdentixiaTheme.markGradient.opacity(0.3) }
                }
                .frame(width: 132, height: 132).clipShape(Circle())
                .scaleEffect(x: -1, y: 1)
                .overlay(Circle().stroke(color, lineWidth: 4))
                Image(systemName: icon).font(.system(size: 18, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(color, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 3))
            }
            VStack(spacing: 6) {
                Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(IdentixiaTheme.ink)
                Text(outcome.reason).font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft).multilineTextAlignment(.center)
            }
            if let score = outcome.score {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Liveness score").font(.footnote.weight(.semibold)).foregroundStyle(IdentixiaTheme.inkSoft)
                        Spacer()
                        Text(pct(score)).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(color)
                    }
                    ScoreBar(value: score, threshold: policy.threshold)
                }
            }
            HStack(spacing: 8) {
                ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                    let ok = i < done
                    HStack(spacing: 4) {
                        Image(systemName: ok ? "checkmark" : "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(ok ? IdentixiaTheme.pass : IdentixiaTheme.inkFaint)
                        Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 10).frame(maxWidth: .infinity)
                    .background(ok ? IdentixiaTheme.passBackground : IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            MetricGrid(items: [
                ("Challenges", "\(done) of \(names.count)"),
                ("Duration", fix((number(report["durationMs"]) ?? 0) / 1000, 1) + " s"),
                ("Frames checked", "\(list(report["passiveScores"]).count)"),
                ("Same face", number(report["sameFaceSimilarity"]).map(pct) ?? "–"),
                ("Threshold", fix(policy.threshold)),
                ("Session", String((text(report["sessionId"]) ?? "").prefix(8))),
            ])
            PrimaryButton(title: "Try again", icon: "arrow.clockwise", action: start)
            JSONSection(value: report)
        }
        .card(padding: 22, radius: 24)
    }

    private func challengeTitle(_ id: String) -> String {
        switch id {
        case "turn-left": "Turn left"
        case "turn-right": "Turn right"
        case "look-up": "Look up"
        case "look-down": "Look down"
        case "circle-clockwise", "circle-counterclockwise": "Circle"
        case "blink": "Blink"
        case "smile": "Smile"
        case "mouth": "Mouth"
        default: id
        }
    }

    // MARK: Flow

    private func start() {
        task?.cancel()
        let s = ActiveLivenessSession(policy: policy, capabilities: engine.livenessSignals)
        session = s
        phase = s.phase
        prompt = s.prompt
        progress = 0
        actionProgress = 0
        outcome = nil
        error = nil
        task = Task { @MainActor in
            do {
                try await camera.start()
            } catch {
                self.error = error.localizedDescription
                return
            }
            running = true
            while !Task.isCancelled {
                if s.phase == .checking { break }
                if s.phase == .finished { finish(s.cancel(s.failure ?? "The check stopped.")); return }
                guard let frame = await camera.frame() else { try? await Task.sleep(nanoseconds: 30_000_000); continue }
                if let guide = geometry.guide(frame: frame.size) { s.guide = guide }
                let responses: [JSON]
                do { responses = try await measure(s.needs, frame) } catch {
                    finish(s.cancel(error.localizedDescription)); return
                }
                let reading = LivenessReading(responses: responses, frame: frame)
                withAnimation(.easeInOut(duration: 0.2)) {
                    prompt = s.update(reading)
                    phase = s.phase
                    progress = s.progress
                    actionProgress = s.actionProgress
                    outside = s.outside
                    faceFound = reading.faces.count == 1
                }
            }
            guard !Task.isCancelled else { return }
            camera.stop()
            prompt = .checking
            var scores: [Double] = [], responses: [JSON] = []
            var sameFace: Double?
            do {
                for frame in s.checkFrames {
                    let r = try await engine.call("detectPresentationAttack", ["input": ["media": ["image": frame.requestImage]],
                                                                               "options": ["policy": "liveness.passive.v1", "faceSelection": "largest"]])
                    responses.append(r)
                    scores.append(scoreOf(dict(r["result"])["score"]) ?? 0)
                }
                let frames = s.checkFrames
                if frames.count >= 2, engine.allows("compareFaces"), let first = frames.first, let last = frames.last {
                    let r = try await engine.call("compareFaces", ["input": ["probe": ["subject": ["image": first.requestImage]],
                                                                             "reference": ["subject": ["image": last.requestImage]]],
                                                                   "options": ["faceSelection": "largest"]])
                    sameFace = number(dict(r["result"])["similarityScore"])
                }
            } catch {
                finish(s.cancel(error.localizedDescription)); return
            }
            finish(s.finish(scores: scores, responses: responses, sameFace: sameFace))
        }
    }

    private func finish(_ result: LivenessOutcome) {
        camera.stop()
        running = false
        phase = .finished
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { outcome = result }
        onFinish?(result)
    }

    private func stop() {
        task?.cancel()
        task = nil
        camera.stop()
        running = false
    }
}

/// Animated guidance around the oval for the running challenge. The preview is mirrored, so the person's left is the screen's left.
private struct Guidance: View {
    let challenge: LivenessChallenge
    let progress: Double
    let oval: CGRect

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            Canvas { context, _ in
                let cyan = IdentixiaTheme.cyan
                func chevrons(_ center: CGPoint, _ angle: Double) {
                    var c = context
                    c.translateBy(x: center.x, y: center.y)
                    c.rotate(by: .degrees(angle))
                    for i in 0..<3 {
                        let shift = ((t - Double(i) * 0.25).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
                        let alpha = 0.25 + 0.75 * (1 - abs(shift * 2 - 1))
                        let x = CGFloat(i - 1) * 16, s: CGFloat = 11
                        var p = Path()
                        p.move(to: CGPoint(x: x - s / 2, y: -s)); p.addLine(to: CGPoint(x: x + s / 2, y: 0)); p.addLine(to: CGPoint(x: x - s / 2, y: s))
                        c.stroke(p, with: .color(cyan.opacity(alpha)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                }
                let gap: CGFloat = 34
                switch challenge {
                case .turn(let turn):
                    if turn == .left { chevrons(CGPoint(x: oval.minX - gap, y: oval.midY), 180) } else { chevrons(CGPoint(x: oval.maxX + gap, y: oval.midY), 0) }
                case .look(let up):
                    if up { chevrons(CGPoint(x: oval.midX, y: oval.minY - gap * 0.9), -90) } else { chevrons(CGPoint(x: oval.midX, y: oval.maxY + gap * 0.9), 90) }
                case .circle(let clockwise):
                    // A dot travels around the oval in the direction to follow.
                    let sweep: Double = clockwise ? 1 : -1
                    let rx = oval.width / 2 + 18, ry = oval.height / 2 + 18
                    for k in 0..<10 {
                        let a = 2 * Double.pi * (t - Double(k) * 0.025) * sweep - Double.pi / 2
                        let r = 6 - Double(k) * 0.4
                        let center = CGPoint(x: oval.midX + rx * cos(a), y: oval.midY + ry * sin(a))
                        context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(cyan.opacity(1 - Double(k) / 10)))
                    }
                    var arc = Path()
                    arc.addArc(center: .zero, radius: 1, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * progress * sweep), clockwise: !clockwise)
                    let ring = arc.applying(CGAffineTransform(translationX: oval.midX, y: oval.midY).scaledBy(x: rx, y: ry))
                    context.stroke(ring, with: .color(cyan.opacity(0.35)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                default:
                    break
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// A drawn symbol for each challenge, in the Identixia line style.
public struct LivenessGlyph: View {
    let challenge: LivenessChallenge
    let color: Color

    public init(challenge: LivenessChallenge, color: Color) {
        self.challenge = challenge
        self.color = color
    }

    public var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let line = StrokeStyle(lineWidth: s * 0.1, lineCap: .round, lineJoin: .round)
            func arrow(_ angle: Double) {
                var g = context
                g.translateBy(x: c.x, y: c.y)
                g.rotate(by: .degrees(angle))
                var p = Path()
                p.move(to: CGPoint(x: -s * 0.32, y: 0)); p.addLine(to: CGPoint(x: s * 0.32, y: 0))
                p.move(to: CGPoint(x: s * 0.06, y: -s * 0.26)); p.addLine(to: CGPoint(x: s * 0.34, y: 0)); p.addLine(to: CGPoint(x: s * 0.06, y: s * 0.26))
                g.stroke(p, with: .color(color), style: line)
            }
            func face() { context.stroke(Path(ellipseIn: CGRect(x: c.x - s * 0.38, y: c.y - s * 0.44, width: s * 0.76, height: s * 0.88)), with: .color(color), style: line) }
            func dot(_ x: CGFloat, _ y: CGFloat) { context.fill(Path(ellipseIn: CGRect(x: c.x + x - s * 0.05, y: c.y + y - s * 0.05, width: s * 0.1, height: s * 0.1)), with: .color(color)) }
            switch challenge {
            case .turn(let t): arrow(t == .left ? 180 : 0)
            case .look(let up): arrow(up ? -90 : 90)
            case .circle:
                var p = Path()
                p.addArc(center: c, radius: s * 0.36, startAngle: .degrees(-60), endAngle: .degrees(230), clockwise: false)
                let tip = CGPoint(x: c.x + s * 0.36 * cos(-.pi / 3), y: c.y + s * 0.36 * sin(-.pi / 3))
                p.move(to: CGPoint(x: tip.x - s * 0.2, y: tip.y - s * 0.04)); p.addLine(to: tip); p.addLine(to: CGPoint(x: tip.x + s * 0.02, y: tip.y + s * 0.2))
                context.stroke(p, with: .color(color), style: line)
            case .blink:
                var eye = Path()
                eye.move(to: CGPoint(x: c.x - s * 0.42, y: c.y))
                eye.addQuadCurve(to: CGPoint(x: c.x + s * 0.42, y: c.y), control: CGPoint(x: c.x, y: c.y - s * 0.42))
                eye.addQuadCurve(to: CGPoint(x: c.x - s * 0.42, y: c.y), control: CGPoint(x: c.x, y: c.y + s * 0.42))
                eye.move(to: CGPoint(x: c.x - s * 0.3, y: c.y + s * 0.02)); eye.addLine(to: CGPoint(x: c.x + s * 0.3, y: c.y + s * 0.02))
                context.stroke(eye, with: .color(color), style: line)
            case .smile:
                face(); dot(-s * 0.14, -s * 0.1); dot(s * 0.14, -s * 0.1)
                var m = Path()
                m.addArc(center: CGPoint(x: c.x, y: c.y + s * 0.02), radius: s * 0.18, startAngle: .degrees(25), endAngle: .degrees(155), clockwise: false)
                context.stroke(m, with: .color(color), style: line)
            case .openMouth:
                face(); dot(-s * 0.14, -s * 0.12); dot(s * 0.14, -s * 0.12)
                context.stroke(Path(ellipseIn: CGRect(x: c.x - s * 0.1, y: c.y + s * 0.06, width: s * 0.2, height: s * 0.22)), with: .color(color), style: line)
            }
        }
        .accessibilityHidden(true)
    }
}
