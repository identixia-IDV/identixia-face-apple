import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

// MARK: - 1:1 Verification

struct VerifyView: View {
    @State private var probe: FacePhoto?
    @State private var reference: FacePhoto?
    @State private var probeMarks: [Mark] = []
    @State private var referenceMarks: [Mark] = []
    @State private var output: [Block] = []
    @State private var busy = false
    private let intro = "Every face in the probe is compared with every face in the reference. The best pair decides."
    #if os(iOS)
    private let compact = true
    #else
    private let compact = false
    #endif

    var body: some View {
        VStack(spacing: 16) {
            Panel {
                #if os(iOS)
                HStack(alignment: .top, spacing: 10) { probeColumn; referenceColumn }
                #else
                ViewThatFits {
                    HStack(alignment: .top, spacing: 12) { probeColumn; referenceColumn }
                    VStack(spacing: 14) { probeColumn; referenceColumn }
                }
                #endif
                PrimaryButton(title: "Verify", icon: "person.2.badge.gearshape", busy: busy, enabled: probe != nil && reference != nil, action: run)
            }
            Panel(title: "Result", icon: "chart.bar.doc.horizontal") { BlockList(blocks: output.isEmpty ? [.note(intro)] : output) }
        }
    }

    private var probeColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Probe", systemImage: "camera.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(IdentixiaTheme.inkSoft)
            PhotoStage(photo: probe, marks: probeMarks, hint: "A selfie or live capture.", icon: "faceid", compact: compact, onPick: { probe = $0.first; probeMarks = [] })
            PhotoButton(title: "Probe photo") { probe = $0.first; probeMarks = [] }
        }
        .frame(minWidth: compact ? 0 : 260)
    }

    private var referenceColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Reference", systemImage: "person.text.rectangle").font(.system(size: 13, weight: .semibold)).foregroundStyle(IdentixiaTheme.inkSoft)
            PhotoStage(photo: reference, marks: referenceMarks, hint: "An ID portrait or enrolled photo.", icon: "person.crop.artframe", compact: compact, onPick: { reference = $0.first; referenceMarks = [] })
            PhotoButton(title: "Reference photo") { reference = $0.first; referenceMarks = [] }
        }
        .frame(minWidth: compact ? 0 : 260)
    }

    private func run() {
        guard let probe, let reference else { return }
        perform($busy, $output) {
            try await requireBestShot(probe, label: "The probe")
            try await requireBestShot(reference, label: "The reference")
            let op = engine.allows("verifyFace") ? "verifyFace" : "compareFaces", threshold = FaceSettings.threshold
            var options = FaceSettings.faceOptions
            if op == "verifyFace" { options = options.merged(["policy": "verify.selfie.v1", "threshold": threshold]) }
            let r = try await engine.call(op, ["input": ["probe": ["subject": ["image": probe.requestImage]],
                                                         "reference": ["subject": ["image": reference.requestImage]]], "options": options])
            let res = dict(r["result"]), score = scoreOf(res["similarityScore"]) ?? 0, decision = dict(res["decision"])
            let pass = decision.isEmpty ? score >= threshold : text(decision["verdict"]) == "pass"
            func marks(_ faces: Any?, _ best: String?) -> [Mark] {
                list(faces).map(dict).compactMap { f in
                    boxOf(f).map { Mark(box: $0, label: text(f["faceId"]), color: text(f["faceId"]) == best ? (pass ? IdentixiaTheme.pass : IdentixiaTheme.fail) : IdentixiaTheme.inkFaint) }
                }
            }
            let faces = dict(res["faces"])
            probeMarks = marks(faces["probe"], text(res["probeFaceId"]))
            referenceMarks = marks(faces["reference"], text(res["referenceFaceId"]))
            let limit = number(decision["threshold"]) ?? threshold
            var blocks: [Block] = [
                .verdict(pass ? .pass : .fail, pass ? "Same person" : "Different people",
                         "Best pair \(text(res["probeFaceId"]) ?? "f1") ↔ \(text(res["referenceFaceId"]) ?? "f1") · threshold \(fix(limit))", pct(score)),
                .bar(score, limit)]
            let pairs = list(res["pairs"]).map(dict)
            if pairs.count > 1 {
                blocks.append(.table(["Probe", "Reference", "Similarity", "Result"], pairs.map { p in
                    let s = scoreOf(p["similarityScore"]) ?? 0
                    let ok = p["verdict"] != nil ? text(p["verdict"]) == "pass" : s >= threshold
                    return [text(p["probeFaceId"]) ?? "", text(p["referenceFaceId"]) ?? "", pct(s), ok ? "Match" : "No match"]
                }))
            }
            blocks.append(.json(r))
            return blocks
        }
    }
}
