import AVFoundation
import CoreImage
import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

// MARK: - Passive liveness

struct LivenessView: View {
    @State private var photo: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var frames: [FacePhoto] = []
    @State private var output: [Block] = []
    @State private var busy = false
    @State private var importingVideo = false
    private let intro = "Passive liveness detects printed photos, screens, and masks from one image. Deepfake detection checks for generated or swapped faces."

    var body: some View {
        VStack(spacing: 16) {
            Panel {
                PhotoStage(photo: photo, marks: marks, hint: "Choose a selfie. Every face is checked.", icon: "faceid", onPick: { photo = $0.first; marks = [] })
                ViewThatFits {
                    HStack(spacing: 10) { picker; runButton }
                    VStack(spacing: 10) { picker; runButton }
                }
            }
            if engine.allows("assessLiveness") {
                Panel(title: "Video frames", icon: "film.stack") {
                    Text(frames.count == 5 ? "Five frames selected." : "Drop a short video, paste one, or pick five consecutive frames.")
                        .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    VideoDrop(photo: frames.first, onVideo: loadVideo)
                    ViewThatFits {
                        HStack(spacing: 10) { framesPicker; videoPicker; framesButton }
                        VStack(spacing: 10) { framesPicker; videoPicker; framesButton }
                    }
                }
            }
            Panel(title: "Result", icon: "chart.bar.doc.horizontal") { BlockList(blocks: output.isEmpty ? [.note(intro)] : output) }
        }
    }

    private var picker: some View { PhotoButton(title: "Choose selfie") { photo = $0.first; marks = [] } }
    private var runButton: some View { PrimaryButton(title: "Check liveness", icon: "checkmark.shield", busy: busy, enabled: photo != nil, action: run) }
    private var framesPicker: some View {
        PhotoButton(title: "Choose 5 frames", limit: 5) { picked in
            guard picked.count == 5 else { output = [.error(FaceError("Select exactly five frames."))]; return }
            frames = picked
            photo = picked[0]
            marks = []
        }
    }
    private var framesButton: some View { SecondaryButton(title: "Check frames", icon: "film", action: runFrames).disabled(frames.count != 5 || busy) }
    private var videoPicker: some View {
        SecondaryButton(title: "Choose video", icon: "video") { importingVideo = true }
            .fileImporter(isPresented: $importingVideo, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie], allowsMultipleSelection: false) { result in
                guard let url = try? result.get().first else { return }
                loadVideo(url)
            }
    }

    private func loadVideo(_ url: URL) {
        Task {
            do {
                let sampled = try await VideoFrames.sample(url)
                await MainActor.run { frames = sampled; photo = sampled.first; marks = [] }
            } catch {
                await MainActor.run { output = [.error(asFaceError(error))] }
            }
        }
    }

    private func run() {
        guard let photo else { return }
        perform($busy, $output) {
            try await requireBestShot(photo, label: "This selfie")
            let image = photo.requestImage, limit = FaceSettings.liveness
            var blocks: [Block] = [], raw: JSON = [:], faces: [JSON] = []
            func live(_ f: JSON) -> Bool {
                let d = dict(f["decision"])
                return d.isEmpty ? (scoreOf(f["score"]) ?? 0) >= limit : text(d["verdict"]) == "pass"
            }
            if engine.allows("detectPresentationAttack") {
                let r = try await engine.call("detectPresentationAttack", ["input": ["media": ["image": image]], "options": FaceSettings.faceOptions.merged(["policy": "liveness.passive.v1"])])
                raw["presentationAttack"] = r
                let result = dict(r["result"]), s = scoreOf(result["score"]) ?? 0
                faces = list(result["faces"]).map(dict)
                let pass = live(result)
                blocks += [.verdict(pass ? .pass : .fail, pass ? "Live person" : "Presentation attack suspected",
                                    "Largest face \(text(result["faceId"]) ?? "f1") · threshold \(fix(limit))", pct(s)), .bar(s, limit)]
            }
            if engine.allows("detectDeepfake") {
                let r = try await engine.call("detectDeepfake", ["input": ["media": ["image": image]], "options": ["policy": "deepfake.v1"]])
                raw["deepfake"] = r
                let result = dict(r["result"]), s = scoreOf(result["score"]) ?? 0, d = dict(result["decision"])
                let pass = d.isEmpty ? s >= 0.5 : text(d["verdict"]) == "pass"
                blocks.append(.verdict(pass ? .pass : .fail, pass ? "No deepfake detected" : "Deepfake suspected", "Probability the face is authentic", pct(s)))
            }
            marks = faces.compactMap { f in
                boxOf(f).map { Mark(box: $0, label: "\(text(f["faceId"]) ?? "") · \(live(f) ? "Live" : "Spoof") \(pct(scoreOf(f["score"])))", color: live(f) ? IdentixiaTheme.pass : IdentixiaTheme.fail) }
            }
            if faces.count > 1 {
                blocks.append(.table(["Face", "Live score", "Result"], faces.map { [text($0["faceId"]) ?? "", pct(scoreOf($0["score"])), live($0) ? "Live" : "Spoof"] }))
            }
            blocks.append(.json(raw))
            return blocks
        }
    }

    private func runFrames() {
        let picked = frames
        perform($busy, $output) {
            if let first = picked.first { try await requireBestShot(first, label: "The first frame") }
            let r = try await engine.call("assessLiveness", ["input": ["media": ["frames": picked.enumerated().map { ["frameSequence": $0.offset + 1, "image": $0.element.requestImage] }]]])
            let result = dict(r["result"]), s = scoreOf(result["score"]) ?? 0, pass = text(dict(result["decision"])["verdict"]) == "pass"
            return [.verdict(pass ? .pass : .fail, pass ? "Live person" : "Presentation attack suspected", "Temporal liveness from five frames", pct(s)), .bar(s, nil), .json(r)]
        }
    }
}

// MARK: - Camera

/// The front camera. Frames are upright and unmirrored; the preview is mirrored like a selfie.
final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.identixia.face.camera")
    private let context = CIContext()
    private var latest: CIImage?
    private var configured = false

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw FaceError("Allow camera access in Settings to use the camera.") }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if !configured {
                        session.beginConfiguration()
                        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
                        guard let device = Camera.device() else { throw FaceError("This device has no front camera.") }
                        let input = try AVCaptureDeviceInput(device: device)
                        if session.canAddInput(input) { session.addInput(input) }
                        let output = AVCaptureVideoDataOutput()
                        output.alwaysDiscardsLateVideoFrames = true
                        output.setSampleBufferDelegate(self, queue: queue)
                        if session.canAddOutput(output) { session.addOutput(output) }
                        #if os(iOS)
                        if let connection = output.connection(with: .video) {
                            if #available(iOS 17.0, *) {
                                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                            } else if connection.isVideoOrientationSupported {
                                connection.videoOrientation = .portrait
                            }
                            if connection.isVideoMirroringSupported {
                                connection.automaticallyAdjustsVideoMirroring = false
                                connection.isVideoMirrored = false
                            }
                        }
                        #else
                        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                            connection.automaticallyAdjustsVideoMirroring = false
                            connection.isVideoMirrored = false
                        }
                        #endif
                        session.commitConfiguration()
                        configured = true
                    }
                    latest = nil
                    session.startRunning()
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    private static func device() -> AVCaptureDevice? {
        #if os(iOS)
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        #else
        AVCaptureDevice.default(for: .video)
        #endif
    }

    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) { latest = CIImage(cvPixelBuffer: buffer) }
    }

    /// The latest frame, at most `width` pixels wide.
    func frame(width: CGFloat = 640) async -> FacePhoto? {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard let image = latest else { return done.resume(returning: nil) }
                latest = nil
                let scale = min(1, width / image.extent.width)
                let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return done.resume(returning: nil) }
                done.resume(returning: FacePhoto(image: cg, quality: 0.88))
            }
        }
    }
}

#if os(iOS)
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: PreviewView, context: Context) {}
}
#else
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer = preview
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
