import CoreGraphics
import XCTest
@testable import IdentixiaFaceKit

final class IdentixiaFaceKitTests: XCTestCase {
    func testYAMLSubset() {
        let yaml = """
        # product
        product:
          name: "Identixia Full"   # quoted
          edition: full
          version: 2.0.0
        models:
          path: ../../models
        runtime:
          threads: 4
          debug: false
        liveness:
          actions: 3
          turnDegrees: 25.5
        tags:
          - mobile
          - "ios"
        empty:
        """
        let parsed = YAML.parse(yaml)
        let config = ProductConfiguration(values: parsed, base: URL(fileURLWithPath: "/tmp/product"))
        XCTAssertEqual(config.name, "Identixia Full")
        XCTAssertEqual(config.version, "2.0.0")
        XCTAssertEqual(config.threads, 4)
        XCTAssertEqual(config.number("liveness.turnDegrees"), 25.5)
        XCTAssertEqual(config.url("models.path")?.path, "/models")
        XCTAssertEqual(parsed["tags"] as? [String], ["mobile", "ios"])
        XCTAssertEqual(FaceJSON.bool(FaceJSON.object(parsed["runtime"])["debug"]), false)
    }

    func testYawConvention() {
        XCTAssertEqual(HeadPose(yaw: 25).turn(beyond: 20), .left)
        XCTAssertEqual(HeadPose(yaw: -25).turn(beyond: 20), .right)
        XCTAssertNil(HeadPose(yaw: 10).turn(beyond: 20))
        XCTAssertEqual(HeadPose(face: ["headPose": ["yaw": 12.3, "pitch": 1, "roll": 0]])?.yaw, 12.3)
    }

    func testSessionPassesWithBothTurns() throws {
        var policy = LivenessPolicy()
        policy.actions = 2
        policy.holdReadings = 1
        let session = ActiveLivenessSession(policy: policy)
        XCTAssertEqual(Set(session.sequence), [.left, .right])
        let photo = try XCTUnwrap(FacePhoto(image: blank()))
        func read(_ yaw: Double) {
            session.update(LivenessReading(faces: [(CGRect(x: 120, y: 120, width: 220, height: 260), HeadPose(yaw: yaw))],
                                           frameSize: CGSize(width: 480, height: 640), frame: photo))
        }
        read(0); read(0)
        XCTAssertEqual(session.phase, .action(index: 0, turn: session.sequence[0], returning: false))
        for turn in session.sequence {
            read(turn == .left ? -30 : 30) // the wrong way does not count
            XCTAssertEqual(session.prompt, .turn(turn))
            read(turn == .left ? 30 : -30)
            XCTAssertEqual(session.prompt, .returnToCenter)
            read(0)
        }
        XCTAssertEqual(session.phase, .checking)
        XCTAssertEqual(session.frontalFrames.count, 2)
        let outcome = session.finish(scores: [0.9, 0.8])
        XCTAssertEqual(outcome.status, .live)
        XCTAssertEqual(outcome.score, 0.8)
    }

    func testSecondFaceFailsTheChallenge() throws {
        var policy = LivenessPolicy()
        policy.holdReadings = 1
        let session = ActiveLivenessSession(policy: policy)
        let photo = try XCTUnwrap(FacePhoto(image: blank()))
        let face = (box: CGRect(x: 120, y: 120, width: 220, height: 260), pose: Optional(HeadPose(yaw: 0)))
        let size = CGSize(width: 480, height: 640)
        session.update(LivenessReading(faces: [face], frameSize: size, frame: photo))
        session.update(LivenessReading(faces: [face], frameSize: size, frame: photo))
        session.update(LivenessReading(faces: [face, face], frameSize: size, frame: photo))
        XCTAssertEqual(session.finish(scores: []).status, .failed)
    }

    private func blank() -> CGImage {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return context.makeImage()!
    }
}
