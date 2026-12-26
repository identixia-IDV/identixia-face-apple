import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

/// Yaw in words, from the person's point of view.
func yawText(_ pose: HeadPose) -> String {
    let side = pose.turn(beyond: 5).map { "turned to their \($0.rawValue)" } ?? "facing the camera"
    return "\(fix(pose.yaw, 1))° · \(side)"
}

/// The photo, its picker, and the run button, above the result.
struct PhotoScreen<Extra: View>: View {
    let hint: String
    let intro: String
    let runTitle: String
    let runIcon: String
    @Binding var photo: FacePhoto?
    let marks: [Mark]
    @Binding var output: [Block]
    let busy: Bool
    let run: () -> Void
    @ViewBuilder var extra: Extra
    var body: some View {
        VStack(spacing: 16) {
            Panel {
                extra
                PhotoStage(photo: photo, marks: marks, hint: hint, onPick: { photo = $0.first; output = [] })
                ViewThatFits {
                    HStack(spacing: 10) { picker; runButton }
                    VStack(spacing: 10) { picker; runButton }
                }
            }
            Panel(title: "Result", icon: "chart.bar.doc.horizontal") { BlockList(blocks: output.isEmpty ? [.note(intro)] : output) }
        }
    }
    private var picker: some View { PhotoButton(title: photo == nil ? "Choose photo" : "Change photo") { photo = $0.first; output = [] } }
    private var runButton: some View { PrimaryButton(title: runTitle, icon: runIcon, busy: busy, enabled: photo != nil, action: run) }
}

struct FilterNote: View {
    let quality: Bool
    let openSettings: () -> Void
    @EnvironmentObject private var navigation: Navigation
    var body: some View {
        let on = quality ? FaceFields.pickedQuality : FaceFields.pickedAttributes
        let label = quality ? "Measures" + (FaceFields.family == "server" ? " · method \(FaceFields.qualityMethod)" : "") : "Attributes"
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "slider.horizontal.3").foregroundStyle(IdentixiaTheme.brand)
            Text("\(label): \(on.isEmpty ? "none selected" : on.map(readable).joined(separator: ", "))")
                .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft).lineLimit(2)
            Spacer(minLength: 4)
            Button("Change", action: openSettings).buttonStyle(ChipButtonStyle())
        }
        .id(navigation.tab)
    }
}

// MARK: - Face Detection

struct DetectView: View {
    @State private var photo: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var output: [Block] = []
    @State private var busy = false
    private let intro = "Finds every face and reports its box, confidence, landmarks, and head pose."

    var body: some View {
        PhotoScreen(hint: "Choose a photo with one or more faces.", intro: intro, runTitle: "Detect faces", runIcon: "viewfinder",
                    photo: $photo, marks: marks, output: $output, busy: busy, run: run) { EmptyView() }
            .onChange(of: photo) { _ in marks = [] }
    }

    private func run() {
        guard let photo else { return }
        perform($busy, $output) {
            let image = photo.requestImage
            let started = Date()
            let det = try await engine.call("detectFaces", ["input": ["media": ["image": image]], "options": FaceSettings.detectOptions])
            var faces = FaceJSON.faces(det)
            func merge(_ response: JSON, _ key: String) {
                for item in FaceJSON.faces(response) {
                    if let i = faces.firstIndex(where: { text($0["faceId"]) == text(item["faceId"]) }) { faces[i][key] = item[key] }
                }
            }
            if engine.allows("getFaceLandmarks") && !faces.isEmpty {
                merge(try await engine.call("getFaceLandmarks", ["input": ["media": ["image": image]], "options": FaceSettings.faceOptions, "fields": ["faces.boundingBox", "faces.landmarks"]]), "landmarks")
            }
            if engine.allows("estimateHeadPose") && !faces.isEmpty {
                merge(try await engine.call("estimateHeadPose", ["input": ["media": ["image": image]], "options": FaceSettings.faceOptions, "fields": ["faces.headPose"]]), "headPose")
            }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            marks = faces.enumerated().compactMap { i, f in
                guard let box = boxOf(f) else { return nil }
                let points = list(dict(f["landmarks"])["points"]).map(dict).compactMap { p -> CGPoint? in
                    guard let x = number(p["x"]), let y = number(p["y"]) else { return nil }
                    return CGPoint(x: x, y: y)
                }
                return Mark(box: box, label: text(f["faceId"]), color: faceColor(i), points: points)
            }
            let orientation = text(dict(det["result"])["orientation"]) ?? "NORMAL"
            var blocks: [Block] = [.verdict(faces.isEmpty ? .warn : .pass, faces.isEmpty ? "No face detected" : "\(plural(faces.count, "face")) detected",
                                            "Orientation \(orientation.lowercased()) · \(ms) ms", nil)]
            for (i, f) in faces.enumerated() {
                let box = boxOf(f)
                var metrics: [(String, String)] = [("Confidence", pct(number(f["confidence"])))]
                if let box { metrics.append(("Size", "\(Int(box.width.rounded())) × \(Int(box.height.rounded())) px")) }
                if let pose = HeadPose(face: f) {
                    metrics += [("Yaw", yawText(pose)), ("Pitch", fix(pose.pitch, 1) + "°"), ("Roll", fix(pose.roll, 1) + "°")]
                }
                let points = list(dict(f["landmarks"])["points"])
                if !points.isEmpty { metrics.append(("Landmarks", "\(points.count) points")) }
                blocks.append(.face(text(f["faceId"]) ?? "f\(i + 1)", faceColor(i), nil, [.metrics(metrics)]))
            }
            blocks.append(.json(det))
            return blocks
        }
    }
}

// MARK: - Quality

struct QualityView: View {
    let openSettings: () -> Void
    @State private var photo: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var output: [Block] = []
    @State private var busy = false
    private let intro = "Grades each face for enrollment: best shot, blur, exposure, closed eyes, occlusion, and pose."

    var body: some View {
        PhotoScreen(hint: "Choose a photo to grade every face for enrollment.", intro: intro, runTitle: "Assess quality", runIcon: "wand.and.stars",
                    photo: $photo, marks: marks, output: $output, busy: busy, run: run) { FilterNote(quality: true, openSettings: openSettings) }
            .onChange(of: photo) { _ in marks = [] }
    }

    private func run() {
        guard let photo else { return }
        perform($busy, $output) {
            let fields = FaceFields.qualityFields
            if fields.isEmpty { throw FaceError("No quality measure is selected. Choose measures in Settings.") }
            let started = Date()
            let r = try await engine.call("assessFaceQuality", ["input": ["media": ["image": photo.requestImage]],
                                                                 "options": FaceSettings.faceOptions.merged(FaceFields.qualityOptions), "fields": fields])
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let faces = FaceJSON.faces(r)
            func best(_ f: JSON) -> Double? { number(dict(f["quality"])["bestShot"]) }
            let min = FaceSettings.bestShot
            func tint(_ f: JSON, _ i: Int) -> Color { best(f).map { $0 >= min ? IdentixiaTheme.pass : IdentixiaTheme.warn } ?? faceColor(i) }
            marks = faces.enumerated().compactMap { i, f in
                boxOf(f).map { Mark(box: $0, label: best(f).map { "\(text(f["faceId"]) ?? "") · \(pct($0))" } ?? text(f["faceId"]), color: tint(f, i)) }
            }
            var detail = "\(FaceFields.pickedQuality.map(readable).joined(separator: ", ")) · \(ms) ms"
            if faces.contains(where: { best($0) != nil }) { detail += " · a best shot of \(pct(min)) or more is ready for enrollment" }
            var blocks: [Block] = [.verdict(faces.isEmpty ? .warn : .pass, faces.isEmpty ? "No face detected" : "\(plural(faces.count, "face")) graded", detail, nil)]
            for (i, f) in faces.enumerated() {
                let q = dict(f["quality"])
                var metrics: [(String, String)] = []
                if let b = best(f) { metrics.append(("Best shot", pct(b))) }
                if q["blurriness"] != nil { metrics.append(("Blur", pct(number(q["blurriness"])))) }
                if q["blur"] != nil { metrics.append(("Blur", fix(number(q["blur"])))) }
                if q["overexposure"] != nil { metrics.append(("Overexposed", pct(number(q["overexposure"])))) }
                if q["underexposure"] != nil { metrics.append(("Underexposed", pct(number(q["underexposure"])))) }
                if q["brightness"] != nil { metrics.append(("Brightness", fix(number(q["brightness"])))) }
                if q["noise"] != nil { metrics.append(("Noise", fix(number(q["noise"])))) }
                if let eyes = q["eyesClosed"] as? JSON { metrics.append(("Eyes closed", "L \(pct(number(eyes["left"]))) · R \(pct(number(eyes["right"])))")) }
                if q["occludedZones"] != nil { metrics.append(("Occluded zones", "\(list(q["occludedZones"]).count)")) }
                if let pose = HeadPose(face: f) { metrics.append(("Yaw", yawText(pose))); metrics.append(("Pitch", fix(pose.pitch, 1) + "°")) }
                var children: [Block] = [.metrics(metrics)]
                if let b = best(f) { children.append(.bar(b, min)) }
                blocks.append(.face(text(f["faceId"]) ?? "f\(i + 1)", tint(f, i), best(f).map { $0 >= min ? "Enrollment ready" : "Retake" }, children))
            }
            blocks.append(.json(r))
            return blocks
        }
    }
}

// MARK: - Attributes & Age

struct AttributesView: View {
    let openSettings: () -> Void
    @State private var photo: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var output: [Block] = []
    @State private var busy = false
    private let intro = "Estimates age and reads attributes such as gender, glasses, facial hair, headwear, and expression."
    private var selectable: Bool { engine.allows("getFaceAttributes") }

    var body: some View {
        PhotoScreen(hint: "Choose a photo to estimate age and attributes for every face.", intro: intro, runTitle: "Analyze faces", runIcon: "person.text.rectangle",
                    photo: $photo, marks: marks, output: $output, busy: busy, run: run) {
            if selectable { FilterNote(quality: false, openSettings: openSettings) }
        }
        .onChange(of: photo) { _ in marks = [] }
    }

    private func run() {
        guard let photo else { return }
        perform($busy, $output) {
            try await requireBestShot(photo)
            let image = photo.requestImage
            let fields = ["faces.boundingBox"] + FaceFields.attributeFields
            if selectable && fields.count == 1 { throw FaceError("No attribute is selected. Choose attributes in Settings.") }
            let started = Date()
            let r = selectable
                ? try await engine.call(engine.allows("analyzeFaces") ? "analyzeFaces" : "getFaceAttributes",
                                        ["input": ["media": ["image": image]], "options": FaceSettings.faceOptions.merged(FaceFields.attributeOptions), "fields": fields])
                : try await engine.call("estimateAge", ["input": ["media": ["image": image]], "options": FaceSettings.faceOptions])
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let result = dict(r["result"]), faces = list(result["faces"]).map(dict)
            func age(_ f: JSON) -> Double? {
                let a = dict(f["attributes"])
                return number(f["estimatedAgeYears"]) ?? number(a["age"]) ?? number(dict(a["demographics"])["age"]) ?? (faces.count == 1 ? number(result["estimatedAgeYears"]) : nil)
            }
            marks = faces.enumerated().compactMap { i, f in
                boxOf(f).map { Mark(box: $0, label: (text(f["faceId"]) ?? "") + (age(f).map { " · \(Int($0.rounded())) y" } ?? ""), color: faceColor(i)) }
            }
            var detail: [String] = []
            if selectable { detail.append(FaceFields.pickedAttributes.map(readable).joined(separator: ", ")) }
            if let largest = number(result["estimatedAgeYears"]) { detail.append("Largest face \(fix(largest, 1)) years") }
            detail.append("\(ms) ms")
            var blocks: [Block] = [.verdict(faces.isEmpty ? .warn : .pass, faces.isEmpty ? "No face detected" : "\(plural(faces.count, "face")) analyzed", detail.joined(separator: " · "), nil)]
            for (i, f) in faces.enumerated() {
                var a = dict(f["attributes"])
                if let demo = a["demographics"] as? JSON {
                    if a["gender"] == nil { a["gender"] = demo["gender"] }
                    if a["ethnicity"] == nil { a["ethnicity"] = demo["ethnicity"] }
                    a["demographics"] = nil
                }
                a["age"] = nil
                var metrics: [(String, String)] = []
                if let years = age(f) { metrics.append(("Age", fix(years, 1) + " years")) }
                let order = FaceFields.allAttributes
                for key in a.keys.sorted(by: { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }) {
                    metrics.append((readable(key), valueText(a[key])))
                }
                blocks.append(.face(text(f["faceId"]) ?? "f\(i + 1)", faceColor(i), nil, [.metrics(metrics)]))
            }
            blocks.append(.json(r))
            return blocks
        }
    }
}
