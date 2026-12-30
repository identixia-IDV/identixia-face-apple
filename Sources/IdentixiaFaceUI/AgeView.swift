import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

/// Estimates the age of the largest face and compares it with the minimum age in Settings.
struct AgeVerificationView: View {
    @State private var photo: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var output: [Block] = []
    @State private var busy = false
    private let intro = "Estimates the age of the largest face and compares it with the minimum age in Settings."

    var body: some View {
        PhotoScreen(hint: "Choose a photo with one face.", intro: intro, runTitle: "Verify age", runIcon: "person.crop.circle.badge.checkmark",
                    photo: $photo, marks: marks, output: $output, busy: busy, run: run) { EmptyView() }
            .onChange(of: photo) { _ in marks = [] }
    }

    private func run() {
        guard let photo else { return }
        perform($busy, $output) {
            try await requireBestShot(photo)
            let minimum = FaceSettings.minimumAge
            let started = Date()
            let r = try await engine.call("estimateAge", ["input": ["media": ["image": photo.requestImage]], "options": FaceSettings.faceOptions])
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let result = dict(r["result"]), faces = list(result["faces"]).map(dict)
            func age(_ f: JSON) -> Double? {
                let a = dict(f["attributes"])
                return number(f["estimatedAgeYears"]) ?? number(a["age"]) ?? number(dict(a["demographics"])["age"])
                    ?? (faces.count == 1 ? number(result["estimatedAgeYears"]) : nil)
            }
            marks = faces.enumerated().compactMap { i, f in
                boxOf(f).map { Mark(box: $0, label: (text(f["faceId"]) ?? "") + (age(f).map { " · \(Int($0.rounded())) y" } ?? ""), color: faceColor(i)) }
            }
            let largest = faces.max { a, b in
                let ba = boxOf(a), bb = boxOf(b)
                return (ba?.width ?? 0) * (ba?.height ?? 0) < (bb?.width ?? 0) * (bb?.height ?? 0)
            }
            guard let years = largest.flatMap(age) ?? number(result["estimatedAgeYears"]) else {
                return [.verdict(.warn, faces.isEmpty ? "No face detected" : "Age not estimated", "Use one clear, frontal face. \(ms) ms", nil), .json(r)]
            }
            let pass = years >= Double(minimum)
            return [
                .verdict(pass ? .pass : .fail, pass ? "Age check passed" : "Age check failed",
                         "Estimated \(fix(years, 1)) years · minimum \(minimum) · \(ms) ms", "\(Int(years.rounded()))"),
                .note("This is an age estimate from the face, not a check of an identity document."),
                .json(r),
            ]
        }
    }
}
