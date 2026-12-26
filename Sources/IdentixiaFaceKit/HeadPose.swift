import Foundation

/// A direction from the person's own point of view.
public enum HeadTurn: String, CaseIterable, Codable {
    case left, right

    public var opposite: HeadTurn { self == .left ? .right : .left }
}

/// Head pose angles in degrees, as the SDK reports them.
///
/// Every Identixia library and pose method uses one convention: `yaw` is positive when the person turns
/// their head to their own left. In an unmirrored camera image the face then points toward the image's
/// right edge; in a mirrored selfie preview it points toward the screen's left edge. `pitch` is positive when the
/// person looks up and negative when they look down.
public struct HeadPose: Equatable {
    public var yaw: Double
    public var pitch: Double
    public var roll: Double

    public init(yaw: Double, pitch: Double = 0, roll: Double = 0) {
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }

    /// Reads `headPose`, or quality `angles`, from a face result.
    public init?(face: JSONObject) {
        let pose = face["headPose"] != nil ? FaceJSON.object(face["headPose"]) : FaceJSON.object(FaceJSON.object(face["quality"])["angles"])
        guard let yaw = FaceJSON.number(pose["yaw"]) else { return nil }
        self.init(yaw: yaw, pitch: FaceJSON.number(pose["pitch"]) ?? 0, roll: FaceJSON.number(pose["roll"]) ?? 0)
    }

    /// The person's own left or right when the head is turned by at least `degrees`.
    public func turn(beyond degrees: Double) -> HeadTurn? {
        if yaw >= degrees { return .left }
        if yaw <= -degrees { return .right }
        return nil
    }

    /// Signed progress toward a turn, in degrees: positive while turning that way.
    public func degrees(toward turn: HeadTurn) -> Double { turn == .left ? yaw : -yaw }

    public func isFrontal(within degrees: Double) -> Bool { abs(yaw) < degrees && abs(pitch) < degrees * 1.6 }
}
