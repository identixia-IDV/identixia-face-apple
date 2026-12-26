import CoreGraphics
import Foundation

/// One face in a frame, with the track it belongs to and the measurements the session asked for.
public struct TrackedFace {
    public var trackId: String
    /// The person this face belongs to; a person who leaves and comes back keeps the same id.
    public var personId: String?
    /// How many tracks this person has had: 2 or more means they came back.
    public var visits: Int
    public var box: CGRect
    public var bestShot: Double?
    public var face: JSONObject
}

/// A person followed across frames. `best` is the crop from the frame where the SDK's best-shot score peaked.
public final class FaceTrack: Identifiable {
    public let id: String
    public internal(set) var personId: String?
    public internal(set) var visits = 1
    public var returned: Bool { visits > 1 }
    public let startedAt: Date
    public internal(set) var lastSeenAt: Date
    public internal(set) var frames = 0
    public internal(set) var missed = 0
    public internal(set) var latest: JSONObject = [:]
    public internal(set) var bestScore = -1.0
    public internal(set) var best: FacePhoto?
    public internal(set) var ended = false
    public var seconds: Double { lastSeenAt.timeIntervalSince(startedAt) }

    init(id: String, at date: Date) {
        self.id = id
        startedAt = date
        lastSeenAt = date
    }
}

/// A capture session on the SDK or server: each submitted frame is matched to tracks by box overlap.
///
/// Every session requests the box and the best-shot score; `attributes` adds per-frame measurements, such as
/// `headPose`, `occludedZones`, `age`, or `smile`. Only the networks those fields name run on each frame.
public final class FaceTracker {
    public let attributes: [String]
    public let maxMissedFrames: Int
    public private(set) var sessionId: String?
    private var order: [String] = []
    private var byId: [String: FaceTrack] = [:]
    private var sequence = 0
    private let started = Date()
    private var known: [(String, String)] = []
    private var assigned: [String: String] = [:]
    private var personTracks: [String: Set<String>] = [:]
    private var personSeq = 0

    public var tracks: [FaceTrack] { order.compactMap { byId[$0] } }

    public init(attributes: [String] = [], maxMissedFrames: Int = FaceSettings.trackMaxMissedFrames) {
        self.attributes = attributes
        self.maxMissedFrames = maxMissedFrames
    }

    public var eventFields: [String] { ["faces.boundingBox", "faces.quality.bestShot"] + attributes.map(FaceTracker.field) }

    public func start() async throws {
        let r = try await FaceEngine.shared.call("startSession", ["input": ["kind": "capture", "eventFields": eventFields,
                                                                              "trackMaxMissedFrames": maxMissedFrames,
                                                                              "reidentify": FaceSettings.reidentify,
                                                                              "reidentifyThreshold": FaceSettings.reidentifyThreshold] as JSONObject])
        sessionId = FaceJSON.string(FaceJSON.object(r["result"])["sessionId"])
        known = []; assigned = [:]; personTracks = [:]; personSeq = 0
    }

    /// Runs one frame, updates the tracks, and returns the faces in it.
    @discardableResult
    public func submit(_ frame: FacePhoto) async throws -> [TrackedFace] {
        sequence += 1
        var input: JSONObject = ["frame": ["frameSequence": sequence, "timestampMs": Int(Date().timeIntervalSince(started) * 1000),
                                           "image": frame.requestImage] as JSONObject]
        if let sessionId { input["sessionId"] = sessionId }
        let r = try await FaceEngine.shared.call("submitFrame", ["input": input])
        var faces: [TrackedFace] = []
        for face in FaceJSON.faces(r) {
            guard let id = FaceJSON.string(face["trackId"]), let box = FaceJSON.boundingBox(face) else { continue }
            let score = FaceJSON.score(FaceJSON.object(face["quality"])["bestShot"])
            var marked = face
            if let person = try await identify(id, box: box, score: score, frame: frame) {
                marked["personId"] = person
                marked["visits"] = personTracks[person]?.count ?? 1
            } else if FaceSettings.reidentify {
                marked.removeValue(forKey: "personId")
            }
            faces.append(TrackedFace(trackId: id, personId: FaceJSON.string(marked["personId"]), visits: Int(FaceJSON.number(marked["visits"]) ?? 1), box: box, bestShot: score, face: marked))
        }
        let now = Date()
        let seen = Set(faces.map(\.trackId))
        for face in faces {
            let score = face.bestShot ?? 0
            let ready = score >= FaceSettings.bestShot
            guard ready || byId[face.trackId] != nil else { continue }
            let track = byId[face.trackId] ?? {
                let t = FaceTrack(id: face.trackId, at: now)
                byId[face.trackId] = t
                order.append(face.trackId)
                return t
            }()
            track.lastSeenAt = now
            track.frames += 1
            track.missed = 0
            track.ended = false
            track.latest = face.face
            if let person = face.personId { track.personId = person; track.visits = face.visits }
            if ready && (track.best == nil || score > track.bestScore) {
                track.bestScore = score
                if let crop = frame.crop(face.box, margin: 0.25, maxSide: 320) { track.best = crop }
            }
        }
        for track in byId.values where !seen.contains(track.id) && !track.ended {
            track.missed += 1
            if track.missed > maxMissedFrames { track.ended = true }
        }
        return faces
    }

    public func finish() async {
        guard let id = sessionId else { return }
        sessionId = nil
        _ = try? await FaceEngine.shared.call("finishSession", ["input": ["sessionId": id, "drain": false] as JSONObject])
        byId.values.forEach { $0.ended = true }
        known = []; assigned = [:]; personTracks = [:]
    }

    private func identify(_ trackId: String, box: CGRect, score: Double?, frame: FacePhoto) async throws -> String? {
        if let person = assigned[trackId] { return person }
        guard FaceSettings.reidentify, FaceEngine.shared.allows("compareFaces"), let score, score >= FaceSettings.bestShot,
              let crop = frame.crop(box, margin: 0.25, maxSide: 240) else { return nil }
        var bestId: String?
        var bestScore = -1.0
        for (personId, photo) in known {
            let r = try await FaceEngine.shared.call("compareFaces", ["input": ["probe": ["subject": ["image": crop.requestImage]],
                                                                                "reference": ["subject": ["image": ["base64": photo]]]],
                                                                      "options": ["faceSelection": "largest"]])
            let similarity = FaceJSON.score(FaceJSON.object(r["result"])["similarityScore"]) ?? 0
            if similarity > bestScore { bestScore = similarity; bestId = personId }
        }
        let personId: String
        if let bestId, bestScore >= FaceSettings.reidentifyThreshold { personId = bestId }
        else { personSeq += 1; personId = "person-\(personSeq)" }
        if !known.contains(where: { $0.0 == personId }) { known.append((personId, crop.base64)) }
        assigned[trackId] = personId
        personTracks[personId, default: []].insert(trackId)
        return personId
    }

    /// The optional measurements a session can add, by model family.
    public static let optional: [String: [String]] = [
        "mobile": ["headPose", "occludedZones", "age", "gender", "ethnicity", "smile", "eyesOpen", "glasses", "headwear", "facialHair", "hairType", "hairColor"],
        "server": ["headPose", "age", "gender", "ethnicity", "emotion", "smile", "glasses", "headwear", "mask", "facialHair", "hairType", "hairColor", "makeup"],
    ]

    public static var available: [String] {
        let engine = FaceEngine.shared
        let family = engine.isRemote || engine.usesServerModels ? "server" : "mobile"
        return (optional[family] ?? []).filter { name in
            switch name {
            case "headPose": engine.allows("estimateHeadPose")
            case "occludedZones": engine.allows("assessFaceQuality")
            default: engine.allowsAttribute(name) && (engine.allows("getFaceAttributes") || engine.allows("analyzeFaces"))
            }
        }
    }

    public static func field(_ name: String) -> String {
        switch name {
        case "headPose": "faces.headPose"
        case "occludedZones": "faces.quality.occludedZones"
        default: "faces.attributes." + name
        }
    }
}

/// Waits for a frame good enough to enroll or identify: the largest face's best-shot score reaches `quality`, the head
/// is within `maxAngle` degrees of frontal, and the face fills enough of the frame. After `seconds` the best frame so far is used.
public final class BestShotCapture {
    public let quality: Double
    public let seconds: Int
    public let maxAngle: Double
    public let minFaceFraction: CGFloat
    private let tracker: FaceTracker
    private var started = Date()
    public private(set) var best: FacePhoto?
    public private(set) var bestScore = -1.0
    /// What the person should do next.
    public private(set) var hint = "Look at the camera"
    /// The best score so far as a share of `quality`.
    public private(set) var progress = 0.0

    public init(quality: Double = FaceSettings.autoCaptureQuality, seconds: Int = FaceSettings.autoCaptureSeconds,
                maxAngle: Double = 15, minFaceFraction: CGFloat = 0.22) {
        self.quality = quality
        self.seconds = seconds
        self.maxAngle = maxAngle
        self.minFaceFraction = minFaceFraction
        tracker = FaceTracker(attributes: FaceEngine.shared.allows("estimateHeadPose") ? ["headPose"] : [], maxMissedFrames: 3)
    }

    public func start() async throws {
        try await tracker.start()
        started = Date()
    }

    /// Feeds a frame; returns true when the capture is complete.
    public func submit(_ frame: FacePhoto) async throws -> Bool {
        let faces = try await tracker.submit(frame)
        if let face = faces.max(by: { $0.box.width * $0.box.height < $1.box.width * $1.box.height }) {
            let pose = HeadPose(face: face.face)
            let yaw = abs(pose?.yaw ?? 0), pitch = abs(pose?.pitch ?? 0)
            let fraction = face.box.width / frame.size.width
            let score = face.bestShot ?? 0
            let usable = faces.count == 1 && fraction >= minFaceFraction && yaw <= maxAngle && pitch <= maxAngle
            hint = faces.count > 1 ? "Only one person, please"
                : fraction < minFaceFraction ? "Move closer"
                : yaw > maxAngle || pitch > maxAngle ? "Look straight at the camera"
                : score < quality ? "Hold still in good light"
                : "Captured"
            if usable && score > bestScore {
                bestScore = score
                best = frame.crop(face.box, margin: 0.4)
            }
            progress = min(1, max(0, bestScore) / quality)
            if usable && score >= quality { await tracker.finish(); return true }
            if Date().timeIntervalSince(started) >= Double(seconds), score < quality { hint = "Need a better shot" }
        } else {
            hint = "No face in view"
        }
        return false
    }

    public func cancel() async { await tracker.finish() }
}
