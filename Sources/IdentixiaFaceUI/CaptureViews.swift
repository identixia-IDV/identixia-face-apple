import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

/// A face box from an unmirrored camera frame, placed on the mirrored, aspect-fill preview of size `view`.
func previewRect(_ box: CGRect, frame: CGSize, view: CGSize) -> CGRect {
    let scale = max(view.width / frame.width, view.height / frame.height)
    let dx = (view.width - frame.width * scale) / 2, dy = (view.height - frame.height * scale) / 2
    let left = dx + box.minX * scale, right = dx + box.maxX * scale
    return CGRect(x: view.width - right, y: dy + box.minY * scale, width: right - left, height: box.height * scale)
}

private func trackIndex(_ id: String) -> Int { (Int(id.filter(\.isNumber)) ?? abs(id.hashValue)) - 1 }

/// "Person 3" for person-3; the track id when re-identification is off.
private func personLabel(_ personId: String?, _ trackId: String) -> String {
    guard let personId, let n = Int(personId.filter(\.isNumber)) else { return trackId }
    return "Person \(n)"
}

// MARK: - Tracker

struct TrackerView: View {
    let visible: Bool
    @StateObject private var camera = Camera()
    @State private var tracker: FaceTracker?
    @State private var faces: [TrackedFace] = []
    @State private var frameSize = CGSize.zero
    @State private var tick = 0
    @State private var fps = 0.0
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var attributes = FaceSettings.trackerAttributes.filter(FaceTracker.available.contains)
    private var running: Bool { task != nil }

    var body: some View {
        VStack(spacing: 16) {
            Panel {
                ZStack {
                    IdentixiaTheme.night
                    if running {
                        CameraPreview(session: camera.session)
                        GeometryReader { geo in
                            Canvas { context, size in
                                guard frameSize.width > 0 else { return }
                                for face in faces {
                                    let r = previewRect(face.box, frame: frameSize, view: size)
                                    let ready = face.bestShot.map { $0 >= FaceSettings.bestShot }
                                    let color = ready == true ? IdentixiaTheme.pass : ready == false ? IdentixiaTheme.warn : IdentixiaTheme.faceColor(max(0, trackIndex(face.personId ?? face.trackId)))
                                    context.stroke(Path(roundedRect: r, cornerRadius: 8), with: .color(color), lineWidth: 2.5)
                                    let label = personLabel(face.personId, face.trackId) + (face.visits > 1 ? " · back" : "") + (face.bestShot.map { " · " + pct($0) + (ready == true ? " · Ready" : " · Retake") } ?? "")
                                    let resolved = context.resolve(Text(label).font(.system(size: 12, weight: .bold)).foregroundColor(.white))
                                    let m = resolved.measure(in: CGSize(width: 300, height: 30))
                                    let tag = CGRect(x: r.minX, y: max(0, r.minY - m.height - 10), width: m.width + 12, height: m.height + 6)
                                    context.fill(Path(roundedRect: tag, cornerRadius: 6), with: .color(color))
                                    context.draw(resolved, at: CGPoint(x: tag.minX + 6, y: tag.minY + 3), anchor: .topLeading)
                                }
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        }
                        VStack {
                            HStack(spacing: 6) {
                                chip("\(Int(fps.rounded())) fps")
                                chip(plural(faces.count, "face"))
                                chip(plural(tracker?.tracks.count ?? 0, "track"))
                                let people = Set((tracker?.tracks ?? []).compactMap(\.personId)).count
                                if people > 0 { chip(people == 1 ? "1 person" : "\(people) people") }
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(10)
                    } else {
                        VStack(spacing: 10) {
                            ZStack {
                                Circle().fill(IdentixiaTheme.markGradient).frame(width: 60, height: 60)
                                Image(systemName: "dot.viewfinder").font(.system(size: 28, weight: .medium)).foregroundStyle(.white)
                            }
                            Text("Live face tracking").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                            Text("Every face gets a track that follows it from frame to frame, with its best shot and the measurements you choose. A person who leaves and comes back is recognized as the same person.")
                                .font(.footnote).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                        }
                        .padding(24)
                    }
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                if let error { VerdictView(kind: .warn, title: "Tracking stopped", detail: error, big: nil) }
                if running { SecondaryButton(title: "Stop", icon: "stop.fill", action: stop) }
                else { PrimaryButton(title: tracker == nil ? "Start tracking" : "Track again", icon: "play.fill", action: start) }
            }
            Panel(title: "Measurements", icon: "slider.horizontal.3") {
                Text("Each track always gets its box and best-shot score. Add the measurements to run on every frame; each adds its own network.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                    ForEach(FaceTracker.available, id: \.self) { name in
                        let on = attributes.contains(name)
                        Button {
                            attributes = on ? attributes.filter { $0 != name } : FaceTracker.available.filter { attributes.contains($0) || $0 == name }
                            FaceSettings.trackerAttributes = attributes
                        } label: {
                            Text(readable(name)).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(on ? .white : IdentixiaTheme.ink)
                                .frame(maxWidth: .infinity).padding(.vertical, 9)
                                .background(on ? AnyShapeStyle(IdentixiaTheme.brand) : AnyShapeStyle(IdentixiaTheme.surfaceAlt), in: Capsule())
                                .overlay(Capsule().stroke(on ? Color.clear : IdentixiaTheme.line))
                        }
                        .buttonStyle(.plain)
                        .disabled(running)
                    }
                }
                .opacity(running ? 0.6 : 1)
                if running { Text("Stop tracking to change the measurements.").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint) }
            }
            Panel(title: "Tracks", icon: "person.3") {
                let tracks = (tracker?.tracks ?? []).sorted { ($0.ended ? 1 : 0, -$0.lastSeenAt.timeIntervalSince1970) < ($1.ended ? 1 : 0, -$1.lastSeenAt.timeIntervalSince1970) }
                if tracks.isEmpty {
                    Text("Tracks appear here with their best shot as faces enter the camera.").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
                }
                ForEach(tracks.prefix(24)) { track in trackCard(track) }
            }
            .id(tick)
        }
        .onChange(of: visible) { if !$0 { stop() } }
        .onDisappear { stop() }
    }

    private func chip(_ label: String) -> some View {
        Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5).background(Color.black.opacity(0.45), in: Capsule())
    }

    private func trackCard(_ track: FaceTrack) -> some View {
        let color = IdentixiaTheme.faceColor(max(0, trackIndex(track.personId ?? track.id)))
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if let best = track.best { best.image.resizable().scaledToFill() } else { IdentixiaTheme.markGradient }
            }
            .frame(width: 76, height: 76).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color, lineWidth: 2))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(personLabel(track.personId, track.id)).font(.system(size: 15, weight: .bold)).foregroundStyle(IdentixiaTheme.ink)
                    if track.returned {
                        Text("Returned · visit \(track.visits)").font(.system(size: 12, weight: .semibold)).foregroundStyle(IdentixiaTheme.brand)
                            .padding(.horizontal, 8).padding(.vertical, 2).background(IdentixiaTheme.brand.opacity(0.1), in: Capsule())
                    }
                    Text(track.ended ? "Ended" : "In view").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(track.ended ? IdentixiaTheme.inkFaint : IdentixiaTheme.pass)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background((track.ended ? IdentixiaTheme.inkFaint : IdentixiaTheme.pass).opacity(0.1), in: Capsule())
                }
                Text("\(track.personId == nil ? "" : track.id + " · ")\(plural(track.frames, "frame")) · \(fix(track.seconds, 1)) s · best shot \(pct(max(0, track.bestScore)))")
                    .font(.caption).foregroundStyle(IdentixiaTheme.inkSoft)
                ForEach(measurements(track.latest), id: \.0) { item in
                    HStack(alignment: .top) {
                        Text(item.0).font(.caption).foregroundStyle(IdentixiaTheme.inkFaint).frame(width: 96, alignment: .leading)
                        Text(item.1).font(.caption.weight(.semibold)).foregroundStyle(IdentixiaTheme.ink)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(IdentixiaTheme.line))
    }

    private func measurements(_ face: JSON) -> [(String, String)] {
        attributes.compactMap { name in
            switch name {
            case "headPose":
                let p = dict(face["headPose"])
                guard !p.isEmpty else { return nil }
                return ("Head pose", ["yaw", "pitch", "roll"].map { "\($0) \(number(p[$0]).map { String(Int($0.rounded())) } ?? "–")°" }.joined(separator: " · "))
            case "occludedZones":
                guard let zones = dict(face["quality"])["occludedZones"] else { return nil }
                let n = list(zones).count
                return ("Occluded", n == 0 ? "None" : plural(n, "zone"))
            default:
                guard let value = dict(face["attributes"])[name] else { return nil }
                return (readable(name), valueText(value))
            }
        }
    }

    private func start() {
        error = nil
        let picked = attributes
        task = Task { @MainActor in
            do {
                let t = FaceTracker(attributes: picked)
                try await t.start()
                tracker = t
                try await camera.start()
                var last = Date()
                while !Task.isCancelled {
                    guard let frame = await camera.frame() else { try? await Task.sleep(nanoseconds: 15_000_000); continue }
                    faces = try await t.submit(frame)
                    frameSize = frame.size
                    let now = Date(), rate = 1 / max(0.001, now.timeIntervalSince(last))
                    fps = fps == 0 ? rate : fps * 0.85 + rate * 0.15
                    last = now
                    tick += 1
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                camera.stop()
                task = nil
            }
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        camera.stop()
        faces = []
        if let tracker { Task { await tracker.finish(); tick += 1 } }
    }
}

// MARK: - Auto capture

/// A full-screen camera that takes the photo by itself: the SDK's best-shot score decides when a frontal, sharp,
/// single face is in view, and after the configured time the best frame so far is used. Hands over nil when cancelled.
struct AutoCaptureView: View {
    var title = "Auto capture"
    let done: (FacePhoto?) -> Void
    @StateObject private var camera = Camera()
    @State private var failure: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CameraPreview(session: camera.session).ignoresSafeArea()
            Button { done(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Color.black.opacity(0.35), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
            .padding(16)
            if let failure {
                Text(failure).font(.system(size: 16)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .accessibilityLabel(title)
        .task {
            let capture = BestShotCapture()
            do {
                try await capture.start()
                try await camera.start()
                while !Task.isCancelled {
                    guard let frame = await camera.frame(width: 960) else { try? await Task.sleep(nanoseconds: 15_000_000); continue }
                    if try await capture.submit(frame) { camera.stop(); done(capture.best); return }
                }
                await capture.cancel()
            } catch {
                failure = error.localizedDescription
                camera.stop()
            }
        }
        .onDisappear { camera.stop() }
    }
}

// MARK: - 1:N Identity

private let enrollPhotos = 10
private let bulkPhotos = 100

/// 1:N identity: identify faces against the gallery, enroll people one at a time or in bulk, and manage the gallery.
struct IdentityView: View {
    let visible: Bool
    private let gallery = FaceGalleries.open()
    @State private var people: [GalleryPerson] = []
    @State private var galleryMessage: [Block] = []
    @State private var capturing: ((FacePhoto) -> Void)?
    @State private var confirmClear = false

    @State private var probe: FacePhoto?
    @State private var marks: [Mark] = []
    @State private var result: [Block] = []
    @State private var identifying = false

    @State private var name = ""
    @State private var photos: [FacePhoto] = []
    @State private var enrollMessage: [Block] = []
    @State private var enrolling = false

    @State private var bulk: [PickedImage] = []
    @State private var bulkMessage: [Block] = []
    @State private var bulkBusy = false

    private var groups: [(String, [PickedImage])] {
        var order: [String] = [], grouped: [String: [PickedImage]] = [:]
        for (i, item) in bulk.enumerated() {
            let person = item.name.map(FaceGalleries.personName) ?? "Person \(i + 1)"
            if grouped[person] == nil { order.append(person) }
            grouped[person, default: []].append(item)
        }
        return order.map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 16) {
            Panel(title: "Identify", icon: "magnifyingglass") {
                PhotoStage(photo: probe, marks: marks, hint: "Select or capture a photo. Every face is searched in the gallery.", icon: "person.3", onPick: { probe = $0.first; marks = []; result = [] })
                HStack(spacing: 10) {
                    PhotoButton(title: "Photo") { probe = $0.first; marks = []; result = [] }
                    SecondaryButton(title: "Auto capture", icon: "dot.viewfinder") { capturing = { p in probe = p; marks = []; result = [] } }
                }
                PrimaryButton(title: "Identify", icon: "person.crop.circle.badge.questionmark", busy: identifying, enabled: probe != nil && !people.isEmpty, action: identify)
                BlockList(blocks: result.isEmpty ? [.note(people.isEmpty ? "Enroll people below, then identify everyone in a photo."
                    : "Candidates are ranked by template similarity and confirmed by a face comparison. The best one above the threshold is the match.")] : result)
            }
            Panel(title: "Enroll a person", icon: "person.badge.plus") {
                TextField("Full name or ID", text: $name).fieldStyle().nameInput()
                if !photos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(photos.enumerated()), id: \.offset) { i, p in
                                p.image.resizable().scaledToFill().frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        Button { photos.remove(at: i) } label: {
                                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                                .frame(width: 22, height: 22).background(Color.black.opacity(0.5), in: Circle())
                                        }
                                        .buttonStyle(.plain).padding(4)
                                    }
                            }
                        }
                    }
                }
                Text("Add up to \(enrollPhotos) photos of the same person. Several angles and lighting conditions make identification more reliable.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                PhotoStage(photo: photos.last, hint: "Drop or paste photos of this person.", icon: "person.badge.plus", limit: enrollPhotos, onPick: { photos = Array((photos + $0).prefix(enrollPhotos)) })
                HStack(spacing: 10) {
                    PhotoButton(title: "Photos", limit: enrollPhotos) { photos = Array((photos + $0).prefix(enrollPhotos)) }
                    SecondaryButton(title: "Auto capture", icon: "dot.viewfinder") { capturing = { p in photos = Array((photos + [p]).prefix(enrollPhotos)) } }
                }
                PrimaryButton(title: "Enroll", icon: "person.badge.plus", busy: enrolling,
                              enabled: !photos.isEmpty && !name.trimmingCharacters(in: .whitespaces).isEmpty, action: enroll)
                BlockList(blocks: enrollMessage)
            }
            Panel(title: "Bulk enrollment", icon: "square.stack.3d.up") {
                Text("Select up to \(bulkPhotos) photos named after each person, such as anna-lee.jpg and anna-lee-2.jpg, from Files. Photos with the same name are enrolled as one person; library photos have no names and are enrolled one person each.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                if !groups.isEmpty {
                    MetricGrid(items: [("People", "\(groups.count)"), ("Photos", "\(bulk.count)")])
                    Text(groups.prefix(12).map { $0.1.count > 1 ? "\($0.0) (\($0.1.count))" : $0.0 }.joined(separator: " · ") + (groups.count > 12 ? " …" : ""))
                        .font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                }
                HStack(spacing: 10) {
                    PhotoSourceButton(title: "Select photos", icon: "square.stack.3d.up", limit: bulkPhotos) { bulk = $0; bulkMessage = [] }
                        .disabled(bulkBusy)
                    PrimaryButton(title: groups.isEmpty ? "Enroll all" : "Enroll \(plural(groups.count, "person"))", icon: "person.3.fill",
                                  busy: bulkBusy, enabled: !groups.isEmpty, action: enrollBulk)
                }
                BlockList(blocks: bulkMessage)
            }
            Panel(title: "Gallery", icon: "person.3") {
                Text("\(gallery.location) · \(plural(people.count, "person")) · \(plural(people.reduce(0) { $0 + $1.photos }, "photo"))")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                if people.isEmpty { Text("No one is enrolled yet.").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(people) { person in personCard(person) }
                }
                BlockList(blocks: galleryMessage)
                if !people.isEmpty { SecondaryButton(title: "Clear gallery", icon: "trash") { confirmClear = true } }
            }
            Panel(title: "How it works", icon: "info.circle") {
                Text(gallery.isOnDevice
                     ? "Templates and face crops are stored on this device, sealed with a key held in the Keychain. Nothing leaves the device."
                     : engine.isRemote ? "Templates are stored in your Identixia server's gallery \(FaceSettings.galleryId). Names and thumbnails stay on this device."
                     : "Templates are stored in the SDK gallery \(FaceSettings.galleryId) on this computer.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
            }
        }
        .task(id: visible) { if visible { await refresh() } }
        #if os(iOS)
        .fullScreenCover(isPresented: Binding(get: { capturing != nil }, set: { if !$0 { capturing = nil } })) { autoCapture }
        #else
        .sheet(isPresented: Binding(get: { capturing != nil }, set: { if !$0 { capturing = nil } })) { autoCapture.frame(width: 560, height: 720) }
        #endif
        .confirmationDialog("Remove everyone from the gallery?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove everyone", role: .destructive) { Task { do { try await gallery.clear(); await refresh() } catch { galleryMessage = [.error(asFaceError(error))] } } }
        } message: {
            Text("This deletes every enrollment in \(gallery.location). It cannot be undone.")
        }
    }

    private var autoCapture: some View {
        AutoCaptureView { photo in
            let deliver = capturing
            capturing = nil
            if let photo { deliver?(photo) }
        }
    }

    private func personCard(_ person: GalleryPerson) -> some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumb = person.thumbnail.flatMap({ Data(base64Encoded: $0) }).flatMap({ FacePhoto(data: $0) }) {
                        thumb.image.resizable().scaledToFill()
                    } else {
                        ZStack { IdentixiaTheme.markGradient; Image(systemName: "person.fill").font(.system(size: 30)).foregroundStyle(.white) }
                    }
                }
                .frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button {
                    Task { do { try await gallery.remove(person.id); await refresh() } catch { galleryMessage = [.error(asFaceError(error))] } }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain).padding(4)
                .accessibilityLabel("Remove \(person.name)")
            }
            Text(person.name).font(.system(size: 13, weight: .bold)).foregroundStyle(IdentixiaTheme.ink).lineLimit(1)
            Text(plural(person.photos, "photo")).font(.caption2).foregroundStyle(IdentixiaTheme.inkFaint)
        }
        .padding(8)
        .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(IdentixiaTheme.line))
    }

    private func refresh() async {
        do { people = try await gallery.people() } catch { galleryMessage = [.error(asFaceError(error))] }
    }

    private func identify() {
        guard let photo = probe else { return }
        let count = people.count
        perform($identifying, $result) {
            try await requireBestShot(photo)
            let threshold = FaceSettings.threshold
            let faces = try await gallery.identify(photo, topK: FaceSettings.topK, threshold: threshold)
            marks = faces.compactMap { f in
                f.box.map { Mark(box: $0, label: f.match.map { "\($0.person.name) · \(pct($0.similarity))" } ?? "Unknown",
                                 color: f.match != nil ? IdentixiaTheme.pass : IdentixiaTheme.fail) }
            }
            let known = faces.filter { $0.match != nil }.count
            var blocks: [Block] = [.verdict(known > 0 ? .pass : .fail, known > 0 ? "\(known) of \(plural(faces.count, "face")) identified" : "No enrolled person found",
                                            "\(gallery.location) · \(plural(count, "person")) · threshold \(fix(threshold))", faces.first?.match.map { pct($0.similarity) })]
            for (i, f) in faces.enumerated() {
                let rows = f.candidates.map { [$0.person.name, pct($0.similarity), $0.match ? "Match" : ""] }
                blocks.append(.face(f.faceId, IdentixiaTheme.faceColor(i), f.match?.person.name,
                                    [rows.isEmpty ? .note("No candidates.") : .table(["Candidate", "Similarity", ""], rows)]))
            }
            return blocks
        }
    }

    private func enroll() {
        let picked = photos, display = name.trimmingCharacters(in: .whitespaces)
        perform($enrolling, $enrollMessage) {
            let outcome = try await gallery.enroll(name: display, photos: picked)
            await refresh()
            var blocks: [Block] = []
            if let person = outcome.person {
                blocks.append(.verdict(.pass, "\(person.name) enrolled", "\(plural(outcome.accepted, "photo")) added · \(plural(person.photos, "photo")) in total", nil))
                name = ""
                photos = []
            } else {
                blocks.append(.verdict(.fail, "Not enrolled", "No photo was good enough.", nil))
            }
            if !outcome.rejected.isEmpty { blocks.append(.table(["Skipped"], outcome.rejected.map { [$0] })) }
            return blocks
        }
    }

    private func enrollBulk() {
        let work = groups
        perform($bulkBusy, $bulkMessage) {
            var rows: [[String]] = [], enrolled = 0
            for (index, (person, items)) in work.enumerated() {
                bulkMessage = [.note("Enrolling \(person) · \(index + 1) of \(plural(work.count, "person"))…"), .bar(Double(index) / Double(work.count), nil)]
                var loaded: [FacePhoto] = []
                for item in items {
                    if let data = await item.load(), var photo = FacePhoto(data: data, maxSide: 1280) { photo.name = item.name; loaded.append(photo) }
                }
                let outcome = (try? await gallery.enroll(name: person, photos: loaded)) ?? EnrollOutcome(person: nil, accepted: 0, rejected: ["could not be enrolled"])
                if outcome.person != nil { enrolled += 1 }
                rows.append([person, "\(outcome.accepted) of \(items.count)", outcome.rejected.isEmpty ? "–" : outcome.rejected.joined(separator: "; ")])
            }
            await refresh()
            bulk = []
            return [.verdict(enrolled == work.count ? .pass : enrolled > 0 ? .warn : .fail, "\(enrolled) of \(plural(work.count, "person")) enrolled",
                             "Photos below the quality bar or without a face were skipped.", nil),
                    .table(["Person", "Photos", "Notes"], rows)]
        }
    }
}

func asFaceError(_ error: Error) -> FaceError { error as? FaceError ?? FaceError(error.localizedDescription) }
