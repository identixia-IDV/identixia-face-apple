import CoreGraphics
import Foundation

/// A measurement a challenge needs from each frame, and the SDK call that provides it.
public enum LivenessSignal: String, CaseIterable, Hashable {
    case pose, eyes, smile, mouth

    public var operation: String {
        switch self {
        case .pose: "estimateHeadPose"
        case .eyes, .smile: "getFaceAttributes"
        case .mouth: "getFaceLandmarks"
        }
    }

    public var field: String {
        switch self {
        case .pose: "faces.headPose"
        case .eyes: "faces.attributes.eyesOpen"
        case .smile: "faces.attributes.smile"
        case .mouth: "faces.landmarks"
        }
    }
}

/// One step of an active liveness session.
public enum LivenessChallenge: Equatable, Hashable {
    case turn(HeadTurn)
    case look(up: Bool)
    case circle(clockwise: Bool)
    case blink, smile, openMouth

    public static let kinds = ["turn", "look", "circle", "blink", "smile", "mouth"]

    public var kind: String {
        switch self {
        case .turn: "turn"
        case .look: "look"
        case .circle: "circle"
        case .blink: "blink"
        case .smile: "smile"
        case .openMouth: "mouth"
        }
    }

    public var signal: LivenessSignal {
        switch self {
        case .turn, .look, .circle: .pose
        case .blink: .eyes
        case .smile: .smile
        case .openMouth: .mouth
        }
    }

    public var isMovement: Bool { signal == .pose }

    public var id: String {
        switch self {
        case .turn(let t): "turn-\(t.rawValue)"
        case .look(let up): up ? "look-up" : "look-down"
        case .circle(let clockwise): clockwise ? "circle-clockwise" : "circle-counterclockwise"
        case .blink: "blink"
        case .smile: "smile"
        case .openMouth: "mouth"
        }
    }
}

/// Where the on-screen oval is, in the camera frame: centre and radii as shares of the frame width and height.
public struct OvalGuide: Equatable {
    public var centerX = 0.5, centerY = 0.45, radiusX = 0.36, radiusY = 0.3
    public init() {}
    public init(centerX: Double, centerY: Double, radiusX: Double, radiusY: Double) {
        self.centerX = centerX; self.centerY = centerY; self.radiusX = radiusX; self.radiusY = radiusY
    }
}

/// The active liveness policy. `config.yaml` sets it under `liveness:`.
public struct LivenessPolicy {
    /// Challenges in one session.
    public var actions = 3
    /// Challenge kinds to draw from: turn, look, circle, blink, smile, mouth.
    public var pool = LivenessChallenge.kinds
    /// Degrees of yaw a turn has to reach, and of pitch a look up or down.
    public var turnDegrees = 22.0
    public var lookDegrees = 14.0
    /// Degrees the head has to reach in each direction of a circle.
    public var circleDegrees = 12.0
    /// Degrees of yaw the start, end, and neutral frames may have.
    public var frontalDegrees = 12.0
    /// Eye openness, 0 to 1, below which the eyes count as closed and above which as open.
    public var eyesClosed = 0.3
    public var eyesOpen = 0.6
    /// Smile score, 0 to 1, that counts as a smile and below which the face counts as neutral.
    public var smile = 0.7
    public var smileNeutral = 0.4
    /// Inner lip gap as a share of the mouth width that counts as open, and below which as closed.
    public var mouthOpen = 0.28
    public var mouthClosed = 0.14
    /// Consecutive readings a pose or expression has to hold.
    public var holdReadings = 2
    /// Seconds to get into position, and to finish each challenge.
    public var positionTimeout = 20.0
    public var actionTimeout = 8.0
    /// Seconds the face may leave the oval during a challenge before the session fails.
    public var outsideTolerance = 1.5
    /// The face width as a share of the oval width while positioning.
    public var minFaceFill = 0.55
    public var maxFaceFill = 1.05
    /// The passive liveness score each checked frame needs.
    public var threshold = 0.5
    /// The similarity the first and last frames need, when the product can compare faces.
    public var sameFaceThreshold = 0.7

    public init() {}

    public init(configuration: ProductConfiguration, threshold: Double) {
        func n(_ key: String, _ fallback: Double) -> Double { configuration.number("liveness." + key) ?? fallback }
        actions = max(1, Int(n("actions", Double(actions))))
        if let list = configuration.value("liveness.challenges") as? [Any] {
            let kinds = list.map { "\($0)" }.filter(LivenessChallenge.kinds.contains)
            if !kinds.isEmpty { pool = kinds }
        }
        turnDegrees = n("turnDegrees", turnDegrees)
        lookDegrees = n("lookDegrees", lookDegrees)
        circleDegrees = n("circleDegrees", circleDegrees)
        frontalDegrees = n("frontalDegrees", frontalDegrees)
        positionTimeout = n("positionTimeoutSeconds", positionTimeout)
        actionTimeout = n("actionTimeoutSeconds", actionTimeout)
        sameFaceThreshold = n("sameFaceThreshold", sameFaceThreshold)
        self.threshold = threshold
    }
}

/// What the person has to do next.
public enum LivenessPrompt: Equatable {
    case noFace, multipleFaces, moveCloser, moveBack, center, keepInOval, lookStraight, holdStill, relax, checking
    case act(LivenessChallenge)

    public var text: String {
        switch self {
        case .noFace: "Place your face inside the oval"
        case .multipleFaces: "Only one person should be in view"
        case .moveCloser: "Move closer"
        case .moveBack: "Move a little farther away"
        case .center: "Center your face in the oval"
        case .keepInOval: "Keep your face inside the oval"
        case .lookStraight: "Look straight at the screen"
        case .holdStill: "Hold still"
        case .relax: "Relax your face and look straight ahead"
        case .checking: "Verifying…"
        case .act(let c):
            switch c {
            case .turn(.left): "Slowly turn your head to the left"
            case .turn(.right): "Slowly turn your head to the right"
            case .look(let up): up ? "Slowly look up" : "Slowly look down"
            case .circle: "Slowly move your head in a circle"
            case .blink: "Blink your eyes"
            case .smile: "Smile"
            case .openMouth: "Open your mouth"
            }
        }
    }
}

public enum LivenessPhase: Equatable {
    case positioning
    /// Challenge `index` is running; `armed` once the face was neutral, so the action counts.
    case challenge(index: Int, challenge: LivenessChallenge, armed: Bool)
    /// Every challenge is done; one more frontal frame is taken.
    case final
    case checking
    case finished
}

/// The measurements of one face in one frame. Missing values were not requested.
public struct FaceSignals {
    public var box: CGRect
    public var pose: HeadPose?
    public var eyesOpen: Double?
    public var smile: Double?
    public var mouthOpen: Double?

    public init(box: CGRect, pose: HeadPose? = nil, eyesOpen: Double? = nil, smile: Double? = nil, mouthOpen: Double? = nil) {
        self.box = box; self.pose = pose; self.eyesOpen = eyesOpen; self.smile = smile; self.mouthOpen = mouthOpen
    }

    /// Merges the faces of several responses for one frame, matching each face to the first response's by box overlap.
    public static func of(_ responses: [JSONObject]) -> [FaceSignals] {
        guard let first = responses.first else { return [] }
        return FaceJSON.faces(first).compactMap { face in
            guard let box = FaceJSON.boundingBox(face) else { return nil }
            let all: [JSONObject] = responses.compactMap { r in
                let best = FaceJSON.faces(r).max { overlap(FaceJSON.boundingBox($0), box) < overlap(FaceJSON.boundingBox($1), box) }
                return best.flatMap { overlap(FaceJSON.boundingBox($0), box) > 0.3 ? $0 : nil }
            }
            return FaceSignals(
                box: box,
                pose: all.lazy.compactMap { HeadPose(face: $0) }.first,
                eyesOpen: all.lazy.compactMap(eyesOpenness).first,
                smile: all.lazy.compactMap { FaceJSON.number(FaceJSON.object(FaceJSON.object($0["attributes"])["smile"])["score"]) }.first,
                mouthOpen: all.lazy.compactMap(mouthOpenness).first)
        }
    }

    private static func eyesOpenness(_ face: JSONObject) -> Double? {
        let eyes = FaceJSON.object(FaceJSON.object(face["attributes"])["eyesOpen"])
        let values = ["left", "right"].compactMap { FaceJSON.number(FaceJSON.object(eyes[$0])["openness"]) }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// The inner lip gap over the mouth width, from the `mobile.29` or `server.29` points 22 to 26.
    public static func mouthOpenness(_ face: JSONObject) -> Double? {
        let points = FaceJSON.array(FaceJSON.object(face["landmarks"])["points"]).map(FaceJSON.object)
        guard points.count >= 27 else { return nil }
        func p(_ i: Int) -> CGPoint { CGPoint(x: FaceJSON.number(points[i]["x"]) ?? 0, y: FaceJSON.number(points[i]["y"]) ?? 0) }
        let width = hypot(p(23).x - p(22).x, p(23).y - p(22).y)
        guard width >= 1 else { return nil }
        return hypot(p(26).x - p(25).x, p(26).y - p(25).y) / width
    }

    private static func overlap(_ a: CGRect?, _ b: CGRect) -> Double {
        guard let a else { return 0 }
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
        let inter = i.width * i.height
        return inter / (a.width * a.height + b.width * b.height - inter)
    }
}

/// One reading of a camera frame: the faces the SDK found, in frame pixels.
public struct LivenessReading {
    public var faces: [FaceSignals]
    public var frameSize: CGSize
    public var frame: FacePhoto?

    public init(faces: [FaceSignals], frameSize: CGSize, frame: FacePhoto? = nil) {
        self.faces = faces; self.frameSize = frameSize; self.frame = frame
    }

    /// Builds a reading from the responses of the calls `ActiveLivenessSession.needs` asked for.
    public init(responses: [JSONObject], frame: FacePhoto) {
        self.init(faces: FaceSignals.of(responses), frameSize: frame.size, frame: frame)
    }
}

/// The outcome of a session, with everything needed to audit it.
public struct LivenessOutcome {
    public enum Status: String { case live, spoof, failed }
    public var status: Status
    public var reason: String
    public var score: Double?
    public var selfie: FacePhoto?
    public var report: JSONObject
}

/// A randomized active liveness challenge, independent of any UI.
///
/// Each session draws `policy.actions` challenges from the policy's pool and the `capabilities` the product has:
/// head turns, looking up or down, a head circle, a blink, a smile, and an open mouth, in random order and direction,
/// with at least one head movement and one expression when both are possible. A challenge counts only after the face
/// was neutral, so a held pose or expression cannot pass it.
///
/// For each frame, run the calls for `needs`, then pass the responses to `update(_:)` as a `LivenessReading`. The face
/// has to stay in the `guide` oval for the whole session. When `phase` is `.checking`, run `detectPresentationAttack`
/// on `checkFrames` and, when the product compares faces, the similarity of the first and last of them; then call `finish`.
public final class ActiveLivenessSession {
    public let policy: LivenessPolicy
    public let capabilities: Set<LivenessSignal>
    public let id = UUID().uuidString.lowercased()
    public private(set) var challenges: [LivenessChallenge] = []
    public private(set) var phase: LivenessPhase = .positioning
    public private(set) var prompt: LivenessPrompt = .noFace
    public private(set) var failure: String?
    /// How far the current challenge has gone, 0 to 1.
    public private(set) var actionProgress = 0.0
    /// True while the face is outside the oval during a challenge.
    public private(set) var outside = false
    /// The oval in frame coordinates. The UI sets it from the on-screen oval.
    public var guide = OvalGuide()

    private var held = 0
    private var phaseStarted = Date()
    private var outsideSince: Date?
    private let started = Date()
    private var lastCenter: CGPoint?
    private var startFrame: (photo: FacePhoto, yaw: Double)?
    private var middleFrame: FacePhoto?
    private var endFrame: (photo: FacePhoto, yaw: Double)?
    private var trace: [JSONObject] = []
    private var results: [JSONObject] = []
    private var circle: [Int] = []
    private var peakValue = 0.0

    public init(policy: LivenessPolicy = LivenessPolicy(), capabilities: Set<LivenessSignal> = Set(LivenessSignal.allCases)) {
        self.policy = policy
        self.capabilities = capabilities
        var random = SystemRandomNumberGenerator()
        challenges = plan(&random)
    }

    /// The measurements the next frame needs.
    public var needs: Set<LivenessSignal> {
        switch phase {
        case .challenge(_, let c, _): [c.signal]
        case .positioning, .final: [.pose]
        default: []
        }
    }

    /// Completed share of the session, 0 to 1.
    public var progress: Double {
        let steps = Double(challenges.count + 1)
        switch phase {
        case .positioning: return 0
        case .challenge(let index, _, _): return (Double(index) + actionProgress) / steps
        case .final: return Double(challenges.count) / steps
        default: return 1
        }
    }

    /// The frames for the passive check: looking straight at the camera at the start, between challenges, and at the end.
    public var checkFrames: [FacePhoto] { [startFrame?.photo, middleFrame, endFrame?.photo].compactMap { $0 } }

    private func plan(_ random: inout SystemRandomNumberGenerator) -> [LivenessChallenge] {
        func available(_ kind: String) -> Bool {
            guard policy.pool.contains(kind) else { return false }
            switch kind {
            case "turn", "look", "circle": return capabilities.contains(.pose)
            case "blink": return capabilities.contains(.eyes)
            case "smile": return capabilities.contains(.smile)
            case "mouth": return capabilities.contains(.mouth)
            default: return false
            }
        }
        var kinds = LivenessChallenge.kinds.filter(available)
        if kinds.isEmpty { kinds = ["turn"] }
        let movement = kinds.filter { ["turn", "look", "circle"].contains($0) }
        let expression = kinds.filter { ["blink", "smile", "mouth"].contains($0) }
        var drawn: [String] = []
        if policy.actions >= 2, !movement.isEmpty, !expression.isEmpty {
            drawn.append(movement.randomElement(using: &random)!)
            drawn.append(expression.randomElement(using: &random)!)
        }
        while drawn.count < policy.actions {
            let options = kinds.filter { !drawn.contains($0) }
            drawn.append((options.isEmpty ? kinds : options).randomElement(using: &random)!)
        }
        drawn.shuffle(using: &random)
        // No kind twice in a row; turns alternate direction so two turns cover both sides.
        for i in drawn.indices.dropFirst() where drawn[i] == drawn[i - 1] {
            if let j = drawn.firstIndex(where: { $0 != drawn[i] }) { drawn.swapAt(i, j) }
        }
        var turn: HeadTurn = Bool.random(using: &random) ? .left : .right
        var up = Bool.random(using: &random)
        return drawn.map { kind in
            switch kind {
            case "turn": defer { turn = turn.opposite }; return .turn(turn)
            case "look": defer { up.toggle() }; return .look(up: up)
            case "circle": return .circle(clockwise: Bool.random(using: &random))
            case "blink": return .blink
            case "smile": return .smile
            default: return .openMouth
            }
        }
    }

    /// Advances the session with one reading and returns the prompt to show.
    @discardableResult
    public func update(_ reading: LivenessReading) -> LivenessPrompt {
        guard failure == nil, phase != .checking, phase != .finished else { return prompt }
        let elapsed = Date().timeIntervalSince(phaseStarted)
        let current = phase
        var limit = policy.actionTimeout
        if case .challenge(_, .circle, _) = current { limit *= 1.6 }
        if current == .positioning, elapsed > policy.positionTimeout { return fail("Could not find a steady face inside the oval in time.") }
        if current != .positioning, elapsed > limit { return fail("The challenge was not completed in time.") }
        guard reading.faces.count == 1 else {
            held = 0
            if current != .positioning {
                if reading.faces.count > 1 { return fail("A second face appeared during the challenge.") }
                return away(.keepInOval)
            }
            prompt = reading.faces.isEmpty ? .noFace : .multipleFaces
            return prompt
        }
        let face = reading.faces[0]
        let fw = max(reading.frameSize.width, 1), fh = max(reading.frameSize.height, 1)
        let center = CGPoint(x: face.box.midX / fw, y: face.box.midY / fh)
        let g = guide
        let offset = ((center.x - g.centerX) / g.radiusX).squared + ((center.y - g.centerY) / g.radiusY).squared
        let distance = offset.squareRoot()
        let fill = face.box.width / fw / (2 * g.radiusX)
        if let last = lastCenter, current != .positioning, hypot(center.x - last.x, center.y - last.y) > 0.25 {
            return fail("The face moved too fast or was replaced during the challenge.")
        }
        lastCenter = center
        var entry: JSONObject = ["t": ms(since: started), "phase": phaseName, "offset": round2(distance), "fill": round2(fill)]
        if let p = face.pose { entry["yaw"] = round1(p.yaw); entry["pitch"] = round1(p.pitch) }
        if let v = face.eyesOpen { entry["eyes"] = round2(v) }
        if let v = face.smile { entry["smile"] = round2(v) }
        if let v = face.mouthOpen { entry["mouth"] = round2(v) }
        trace.append(entry)

        if current == .positioning {
            guard let pose = face.pose else { held = 0; prompt = .holdStill; return prompt }
            prompt = fill < policy.minFaceFill ? .moveCloser
                : fill > policy.maxFaceFill ? .moveBack
                : distance > 0.3 ? .center
                : !pose.isFrontal(within: policy.frontalDegrees) ? .lookStraight
                : .holdStill
            guard prompt == .holdStill else { held = 0; return prompt }
            keepFrontal(reading.frame, pose, start: true)
            held += 1
            if held >= policy.holdReadings + 1 { begin(0) }
            return prompt
        }

        // During challenges the head moves, so the face may shift and shrink a little, but it stays in the oval.
        if distance > 0.6 || fill < policy.minFaceFill * 0.7 || fill > policy.maxFaceFill * 1.25 { return away(.keepInOval) }
        if outside { outside = false; outsideSince = nil }

        switch current {
        case .challenge(let index, let c, let armed):
            challenge(index, c, armed, face, reading.frame)
        case .final:
            if let pose = face.pose, pose.isFrontal(within: policy.frontalDegrees) {
                keepFrontal(reading.frame, pose, start: false)
                held += 1
                prompt = .holdStill
                if held >= policy.holdReadings { advance(.checking) }
            } else {
                held = 0
                prompt = .lookStraight
            }
        default: break
        }
        return prompt
    }

    private func challenge(_ index: Int, _ c: LivenessChallenge, _ armed: Bool, _ face: FaceSignals, _ frame: FacePhoto?) {
        if !armed {
            if neutral(c, face) {
                if index == challenges.count / 2, middleFrame == nil, c.isMovement { middleFrame = frame }
                phase = .challenge(index: index, challenge: c, armed: true)
                held = 0
                prompt = .act(c)
            } else {
                held = 0
                prompt = .relax
            }
            return
        }
        prompt = .act(c)
        var done = false
        switch c {
        case .turn(let t):
            if let pose = face.pose {
                let degrees = pose.degrees(toward: t)
                actionProgress = clamp(degrees / policy.turnDegrees)
                peak(degrees)
                done = hold(degrees >= policy.turnDegrees && abs(pose.pitch) < policy.turnDegrees)
            }
        case .look(let up):
            if let pose = face.pose {
                let degrees = up ? pose.pitch : -pose.pitch
                actionProgress = clamp(degrees / policy.lookDegrees)
                peak(degrees)
                done = hold(degrees >= policy.lookDegrees && abs(pose.yaw) < policy.turnDegrees)
            }
        case .circle(let clockwise):
            if let pose = face.pose { done = circle(clockwise, pose) }
        case .blink:
            if let open = face.eyesOpen {
                // Closed, then open again.
                if open <= policy.eyesClosed { peak(1 - open); actionProgress = 0.6 }
                done = actionProgress >= 0.6 && open >= policy.eyesOpen
            }
        case .smile:
            if let s = face.smile {
                actionProgress = clamp(s / policy.smile)
                peak(s)
                done = hold(s >= policy.smile)
            }
        case .openMouth:
            if let m = face.mouthOpen {
                actionProgress = clamp(m / policy.mouthOpen)
                peak(m)
                done = hold(m >= policy.mouthOpen)
            }
        }
        if done {
            results.append(["challenge": c.id, "durationMs": ms(since: phaseStarted), "peak": round2(peakValue)])
            if index + 1 < challenges.count { begin(index + 1) } else { advance(.final) }
        }
    }

    private func neutral(_ c: LivenessChallenge, _ face: FaceSignals) -> Bool {
        switch c.signal {
        case .pose: face.pose?.isFrontal(within: policy.frontalDegrees) == true
        case .eyes: (face.eyesOpen ?? 0) >= policy.eyesOpen
        case .smile: (face.smile ?? 1) < policy.smileNeutral
        case .mouth: (face.mouthOpen ?? 1) < policy.mouthClosed
        }
    }

    /// The circle visits left, up, right, and down in order, from any start.
    private func circle(_ clockwise: Bool, _ pose: HeadPose) -> Bool {
        let t = policy.circleDegrees
        let sector: Int
        if pose.yaw >= t && abs(pose.pitch) < t * 1.5 { sector = 0 }
        else if pose.pitch >= t * 0.8 && abs(pose.yaw) < t * 1.8 { sector = 1 }
        else if pose.yaw <= -t && abs(pose.pitch) < t * 1.5 { sector = 2 }
        else if pose.pitch <= -t * 0.8 && abs(pose.yaw) < t * 1.8 { sector = 3 }
        else { return false }
        // On the mirrored preview, clockwise is the person's left, up, right, down.
        let step = clockwise ? 1 : 3
        if let last = circle.last {
            if sector == (last + step) % 4 { circle.append(sector) } else if sector != last { circle = [sector] }
        } else {
            circle.append(sector)
        }
        actionProgress = Double(max(0, circle.count - 1)) / 3
        return circle.count >= 4
    }

    private func peak(_ value: Double) { peakValue = max(peakValue, value) }
    private func clamp(_ v: Double) -> Double { min(1, max(0, v)) }

    private func hold(_ condition: Bool) -> Bool {
        held = condition ? held + 1 : 0
        return held >= policy.holdReadings
    }

    private func away(_ warning: LivenessPrompt) -> LivenessPrompt {
        let since = outsideSince ?? Date()
        outsideSince = since
        outside = true
        held = 0
        if Date().timeIntervalSince(since) > policy.outsideTolerance { return fail("The face left the oval during the challenge.") }
        prompt = warning
        return prompt
    }

    private func begin(_ index: Int) {
        circle = []
        peakValue = 0
        actionProgress = 0
        advance(.challenge(index: index, challenge: challenges[index], armed: false))
        prompt = .relax
    }

    /// Ends the session with the passive liveness score of each of `checkFrames`, and the first-to-last similarity when known.
    public func finish(scores: [Double], responses: [JSONObject] = [], sameFace: Double? = nil) -> LivenessOutcome {
        phase = .finished
        let changed = sameFace.map { $0 < policy.sameFaceThreshold } ?? false
        if changed, failure == nil { failure = "The face at the end of the challenge is not the face at the start." }
        let live = failure == nil && !scores.isEmpty && scores.allSatisfy { $0 >= policy.threshold }
        let status: LivenessOutcome.Status = failure != nil && !changed ? .failed : live ? .live : .spoof
        let reason = failure ?? (live ? "Every challenge and the passive liveness check passed." : "The passive liveness check found signs of a presentation attack.")
        return LivenessOutcome(status: status, reason: reason, score: scores.min(), selfie: endFrame?.photo ?? startFrame?.photo,
                               report: report(status, scores, responses, sameFace))
    }

    /// Ends the session as failed.
    public func cancel(_ reason: String) -> LivenessOutcome {
        failure = failure ?? reason
        return finish(scores: [])
    }

    // MARK: Private

    private var phaseName: String {
        switch phase {
        case .positioning: "positioning"
        case .challenge(let i, let c, let armed): "\(i + 1)-\(c.id)" + (armed ? "" : "-neutral")
        case .final: "final"
        case .checking: "checking"
        case .finished: "finished"
        }
    }

    private func keepFrontal(_ photo: FacePhoto?, _ pose: HeadPose, start: Bool) {
        guard let photo else { return }
        let yaw = abs(pose.yaw)
        if start {
            if startFrame == nil || yaw < startFrame!.yaw { startFrame = (photo, yaw) }
        } else if endFrame == nil || yaw < endFrame!.yaw {
            endFrame = (photo, yaw)
        }
    }

    private func advance(_ next: LivenessPhase) {
        phase = next
        held = 0
        phaseStarted = Date()
        if next == .final { prompt = .lookStraight }
        if next == .checking { prompt = .checking }
    }

    private func fail(_ reason: String) -> LivenessPrompt {
        failure = reason
        phase = .finished
        return prompt
    }

    private func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }
    private func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private func report(_ status: LivenessOutcome.Status, _ scores: [Double], _ responses: [JSONObject], _ sameFace: Double?) -> JSONObject {
        [
            "sessionId": id,
            "status": status.rawValue,
            "reason": failure ?? NSNull(),
            "durationMs": ms(since: started),
            "policy": ["actions": policy.actions, "pool": policy.pool, "turnDegrees": policy.turnDegrees, "lookDegrees": policy.lookDegrees,
                       "circleDegrees": policy.circleDegrees, "frontalDegrees": policy.frontalDegrees, "holdReadings": policy.holdReadings,
                       "actionTimeoutSeconds": policy.actionTimeout, "threshold": policy.threshold, "sameFaceThreshold": policy.sameFaceThreshold] as JSONObject,
            "challenges": challenges.map(\.id),
            "completed": results,
            "passiveScores": scores,
            "sameFaceSimilarity": sameFace ?? NSNull(),
            "readings": trace.count,
            "trace": Array(trace.suffix(300)),
            "presentationAttack": responses,
        ]
    }
}

private extension CGFloat {
    var squared: CGFloat { self * self }
}
