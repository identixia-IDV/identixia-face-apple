import IdentixiaFaceKit
import SwiftUI

private var engine: FaceEngine { FaceEngine.shared }

// MARK: - Developer

struct DeveloperView: View {
    @State private var operation = FaceEngine.shared.operations.first ?? "detectFaces"
    @State private var request = ""
    @State private var photos: [FacePhoto] = []
    @State private var response = "Choose an operation, select images if it needs them, and run it."
    @State private var running = false

    var body: some View {
        VStack(spacing: 16) {
            Panel(title: "Request", icon: "chevron.left.forwardslash.chevron.right") {
                HStack {
                    Text("Operation").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
                    Spacer()
                    Picker("Operation", selection: $operation) { ForEach(engine.operations.filter { engine.allows($0) }, id: \.self) { Text($0).tag($0) } }
                        .pickerStyle(.menu).labelsHidden().tint(IdentixiaTheme.brand)
                }
                PhotoButton(title: photos.isEmpty ? "Images in request order" : "\(plural(photos.count, "image")) selected", limit: 5) { photos = $0; request = template(operation) }
                TextEditor(text: $request).font(.system(size: 12, design: .monospaced)).frame(minHeight: 240)
                    .scrollContentBackground(.hidden).padding(8)
                    .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(IdentixiaTheme.line))
                    .plainInput()
                PrimaryButton(title: "Run request", icon: "play.fill", busy: running, action: run)
            }
            Panel(title: "Response", icon: "curlybraces") { CodeBlock(text: response) }
        }
        .onAppear { if request.isEmpty { request = template(operation) } }
        .onChange(of: operation) { request = template($0) }
    }

    private func template(_ op: String) -> String {
        let galleryId = FaceSettings.galleryId
        func img(_ i: Int) -> JSON { ["base64": i < photos.count ? "$image\(i)" : ""] }
        var input: JSON = ["media": ["image": img(0)]]
        if ["verifyFace", "compareFaces"].contains(op) { input = ["probe": ["subject": ["image": img(0)]], "reference": ["subject": ["image": img(1)]]] }
        if ["searchFaces", "identifyFace"].contains(op) { input = ["probe": ["subject": ["image": img(0)]], "galleryId": galleryId] }
        if op == "enrollFace" { input = ["galleryId": galleryId, "subjectId": "person-1", "source": ["subject": ["image": img(0)]]] }
        if ["createGallery", "listEnrollments", "getGalleryStatus", "buildGalleryIndex", "deleteGallery"].contains(op) { input = ["galleryId": galleryId] }
        if op == "publishGalleryIndex" { input = ["galleryId": galleryId, "jobId": ""] }
        if op == "removeEnrollment" { input = ["galleryId": galleryId, "templateId": ""] }
        if ["getMachineCode", "getLicenseStatus", "activateLicense", "startSession", "readSessionEvents", "finishSession", "cancelSession"].contains(op) { input = [:] }
        if op == "assessLiveness" && photos.count == 5 { input = ["media": ["frames": (0..<5).map { ["frameSequence": $0 + 1, "image": img($0)] }]] }
        var req: JSON = ["schema": "ix.face/1", "operation": op, "input": input]
        if ["getFaceAttributes", "analyzeFaces"].contains(op) { req["fields"] = ["faces.boundingBox"] + FaceFields.attributeFields }
        if op == "assessFaceQuality" { req["fields"] = FaceFields.qualityFields; req["options"] = FaceFields.qualityOptions }
        if op == "activateLicense" { req["license"] = "" }
        return FaceJSON.pretty(req)
    }

    private func run() {
        running = true
        response = "Running…"
        let source = request, images = photos
        Task {
            do {
                guard let parsed = try JSONSerialization.jsonObject(with: Data(source.utf8)) as? JSON else { throw FaceError("The request must be a JSON object.") }
                func fill(_ value: Any) throws -> Any {
                    if var object = value as? JSON {
                        if let ref = object["base64"] as? String, ref.hasPrefix("$image") {
                            guard let i = Int(ref.dropFirst(6)), i < images.count else { throw FaceError("Select the images this request uses.") }
                            object["base64"] = images[i].base64
                            return object
                        }
                        for (key, item) in object { object[key] = try fill(item) }
                        return object
                    }
                    if let array = value as? [Any] { return try array.map(fill) }
                    return value
                }
                response = FaceJSON.pretty(try await engine.raw(try fill(parsed) as! JSON))
            } catch {
                response = error.localizedDescription
            }
            running = false
        }
    }
}

// MARK: - License

struct LicenseView: View {
    @ObservedObject private var shared = FaceEngine.shared
    @State private var status: [Block] = [.note("Reading license…")]
    @State private var granted: [String] = []
    @State private var refused: [String] = []
    @State private var code = "–"
    @State private var key = ""
    @State private var message: [Block] = []
    @State private var busy = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 16) {
            Panel(title: "Status", icon: shared.isLicensed ? "checkmark.seal.fill" : "exclamationmark.shield") {
                BlockList(blocks: status)
            }
            Panel(title: "How to activate", icon: "list.number") {
                Text(shared.isDesktop
                     ? "A desktop license is bound to this computer. Follow these steps to install a key."
                     : "A mobile license is bound to this app's bundle ID, not to one phone. Follow these steps to install a key.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(activationSteps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(index + 1)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(IdentixiaTheme.brand, in: Circle())
                            Text(step).font(.system(size: 14)).foregroundStyle(IdentixiaTheme.ink).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Panel(title: "Permissions", icon: "checklist") {
                Text(granted.isEmpty ? "No feature is allowed until a license is active." : "What this license allows. Locked features need a license of another type.")
                    .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(LicenseView.features, id: \.0) { key, label in
                        let on = granted.contains(key)
                        Label(label, systemImage: on ? "checkmark.circle.fill" : "lock.fill")
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(on ? IdentixiaTheme.pass : IdentixiaTheme.inkFaint)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
                            .background((on ? IdentixiaTheme.pass : IdentixiaTheme.inkFaint).opacity(0.1), in: Capsule())
                    }
                }
                let blocked = refused.filter { engine.has($0) }
                if !blocked.isEmpty {
                    VerdictView(kind: .warn, title: "This product needs a wider license", detail: "Refused: " + blocked.joined(separator: ", "), big: nil)
                }
            }
            if shared.isDesktop {
                Panel(title: "Machine code", icon: "cpu") {
                    Text("Send this code to Identixia to receive a license for this computer.").font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    CodeBlock(text: code)
                    SecondaryButton(title: copied ? "Copied" : "Copy machine code", icon: copied ? "checkmark" : "doc.on.doc") { copyToClipboard(code); copied = true }
                }
            } else {
                Panel(title: "Bundle ID", icon: "app.badge") {
                    Text("One key covers every install of this bundle ID. Send it to Identixia to receive a license.")
                        .font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    CodeBlock(text: shared.applicationId)
                    SecondaryButton(title: copied ? "Copied" : "Copy bundle ID", icon: copied ? "checkmark" : "doc.on.doc") { copyToClipboard(shared.applicationId); copied = true }
                }
            }
            Panel(title: "Activate", icon: "key.fill") {
                TextEditor(text: $key).font(.system(size: 12, design: .monospaced)).frame(minHeight: 110)
                    .scrollContentBackground(.hidden).padding(8)
                    .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if key.isEmpty { Text("Paste a license key").font(.system(size: 12, design: .monospaced)).foregroundStyle(IdentixiaTheme.inkFaint).padding(14).allowsHitTesting(false) }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(IdentixiaTheme.line))
                    .plainInput()
                PrimaryButton(title: "Activate license", icon: "key", busy: busy, action: activate)
                BlockList(blocks: message)
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let s = dict(try await engine.call("getLicenseStatus")["result"])
            let state: Block = engine.isLicensed ? .verdict(.pass, "License active", text(s["tier"]).map { "Tier \($0)" }, nil)
                : .verdict(.warn, "No active license", "Activate a key below.", nil)
            let permissions = dict(s["permissions"])
            granted = (permissions["features"] as? [Any])?.compactMap { $0 as? String } ?? []
            refused = (permissions["deniedOperations"] as? [Any])?.compactMap { $0 as? String } ?? []
            let bound = dict(s["boundTo"])
            var rows: [(String, String)] = []
            if engine.isLicensed {
                for key in ["customer", "licenseId", "tier", "issuedAt", "expiry", "daysRemaining"] {
                    let v = valueText(s[key])
                    if !v.isEmpty && v != "–" { rows.append((readable(key), v)) }
                }
                if let sdks = (s["sdks"] as? [Any])?.compactMap({ $0 as? String }), !sdks.isEmpty {
                    rows.append(("SDKs", sdks.joined(separator: ", ")))
                }
                if let platforms = s["platforms"] as? String {
                    rows.append(("Platforms", platforms))
                } else if let platforms = (s["platforms"] as? [Any])?.compactMap({ $0 as? String }), !platforms.isEmpty {
                    rows.append(("Platforms", platforms.joined(separator: ", ")))
                }
            }
            if let kind = text(bound["kind"]) {
                let ids = (bound["ids"] as? [Any])?.compactMap { $0 as? String } ?? []
                let boundValue: String
                if kind == "machine", let fp = text(bound["fingerprint"]) {
                    boundValue = fp
                } else if kind == "machine" {
                    boundValue = "This computer"
                } else {
                    boundValue = ids.isEmpty ? readable(kind) : ids.joined(separator: ", ")
                }
                rows.append(("Bound to", boundValue))
                if let plat = text(bound["platform"]) { rows.append(("Binding platform", plat)) }
            }
            status = [state, .metrics(rows)]
        } catch { status = [.error(error as? FaceError ?? FaceError(error.localizedDescription))] }
        if engine.has("getMachineCode") {
            do { code = text(dict(try await engine.call("getMachineCode")["result"])["machineCode"]) ?? "–" } catch { code = error.localizedDescription }
        }
    }

    private var activationSteps: [String] {
        if shared.isDesktop {
            return [
                "Copy the machine code on this page. It starts with IXMC2.",
                "Send that code to Identixia with the product type you need. Say if this computer is a virtual machine or a container, and how many copies will run at once.",
                "If Identixia sends a new grant.json with the key, replace grant.json next to this product, then reopen the app.",
                "Paste the whole license key below and tap Activate license. The key starts with IX2.",
                "Check that Status says License active.",
            ]
        }
        return [
            "Copy the bundle ID on this page.",
            "Send that ID to Identixia with the product type you need. One key can name up to five bundle IDs.",
            "Use the key with the grant.json issued for this app.",
            "Paste the whole license key below and tap Activate license. The key starts with IX2.",
            "Check that Status says License active.",
        ]
    }

    static let features: [(String, String)] = [
        ("detection", "Detection"), ("landmarks", "Landmarks"), ("headPose", "Head pose"), ("quality", "Quality"), ("bestShot", "Best shot"),
        ("eyesOpen", "Eye state"), ("smile", "Smile"), ("attributes", "Attributes"), ("demographics", "Age and gender"), ("tracking", "Tracking"),
        ("reidentification", "Re-identification"), ("templates", "Templates"), ("verification", "1:1 verification"),
        ("identification", "1:N identification"), ("gallery", "Gallery"), ("passiveLiveness", "Passive liveness"),
        ("activeLiveness", "Active liveness"), ("deepfake", "Deepfake detection"),
    ]

    private func activate() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        perform($busy, $message) {
            if value.isEmpty { throw FaceError("Paste a license key first.") }
            try await engine.call("activateLicense", ["license": value])
            key = ""
            await load()
            return [.verdict(.pass, "License activated", engine.isDesktop ? "The key was accepted for this computer." : "The key was accepted for \(engine.applicationId).", nil)]
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @State private var generation = 0
    var body: some View {
        SettingsPanels { FaceSettings.reset(); generation += 1 }.id(generation)
    }
}

private struct SettingsPanels: View {
    let reset: () -> Void
    @State private var threshold = FaceSettings.threshold
    @State private var liveness = FaceSettings.liveness
    @State private var bestShot = FaceSettings.bestShot
    @State private var minimumAge = FaceSettings.minimumAge
    @State private var maxFaces = FaceSettings.maxFaces
    @State private var minFaceSize = FaceSettings.minFaceSize
    @State private var precision = FaceSettings.precision
    @State private var filterThreshold = FaceSettings.filterThreshold
    @State private var autoOrient = FaceSettings.autoOrient
    @State private var faceSelection = FaceSettings.faceSelection
    @State private var topK = FaceSettings.topK
    @State private var captureQuality = FaceSettings.autoCaptureQuality
    @State private var captureSeconds = FaceSettings.autoCaptureSeconds
    @State private var enrollQuality = FaceSettings.minEnrollQuality
    @State private var missed = FaceSettings.trackMaxMissedFrames
    @State private var reidentify = FaceSettings.reidentify
    @State private var reidentifyThreshold = FaceSettings.reidentifyThreshold
    @State private var galleryId = FaceSettings.galleryId
    @State private var server = FaceSettings.server
    @State private var token = FaceSettings.token
    @State private var qualityMethod = FaceFields.qualityMethod
    @State private var attributeMethod = FaceFields.attributeMethod
    @State private var revision = 0
    private var tabs: [IdentixiaFeature] { IdentixiaFeature.tabs(for: engine.edition) }

    var body: some View {
        VStack(spacing: 16) {
            Panel(title: "Decisions", icon: "slider.horizontal.3") {
                if engine.allows("compareFaces") || engine.allows("verifyFace") || engine.allows("identifyFace") {
                    slider("Verification and identification threshold", $threshold) { FaceSettings.threshold = $0 }
                }
                if engine.allows("detectPresentationAttack") { slider("Liveness threshold", $liveness) { FaceSettings.liveness = $0 } }
                if engine.allows("assessFaceQuality") { slider("Best-shot threshold", $bestShot) { FaceSettings.bestShot = $0 } }
                if engine.allows("estimateAge") {
                    Stepper("Minimum age: \(minimumAge)", value: $minimumAge, in: 1...99).onChange(of: minimumAge) { FaceSettings.minimumAge = $0 }
                        .font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                }
            }
            Panel(title: "Detection", icon: "viewfinder") {
                Stepper(value: $minFaceSize, in: 0...400, step: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Minimum face size: \(minFaceSize) px").font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                        Text("Smaller faces are ignored").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint)
                    }
                }
                .onChange(of: minFaceSize) { FaceSettings.minFaceSize = $0 }
                Stepper("Maximum faces per photo: \(maxFaces)", value: $maxFaces, in: 1...50).onChange(of: maxFaces) { FaceSettings.maxFaces = $0 }
                    .font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                slider("Detection precision · higher keeps only clearer faces", $precision) { FaceSettings.precision = $0 }
                slider("Face filter · higher rejects more non-faces", $filterThreshold) { FaceSettings.filterThreshold = $0 }
                Toggle(isOn: $autoOrient) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-orient photos").font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                        Text("Turn a photo with no upright face and search again").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint)
                    }
                }
                .tint(IdentixiaTheme.brand).onChange(of: autoOrient) { FaceSettings.autoOrient = $0 }
                Picker("Faces to process", selection: $faceSelection) {
                    Text("Every face").tag("all")
                    Text("Largest face").tag("largest")
                }
                .pickerStyle(.segmented)
                .onChange(of: faceSelection) { FaceSettings.faceSelection = $0 }
            }
            if tabs.contains(.identity) && IdentixiaFeature.identity.available(engine) {
                Panel(title: "1:N Identity", icon: "person.3") {
                    Stepper("Candidates per face: \(topK)", value: $topK, in: 1...20).onChange(of: topK) { FaceSettings.topK = $0 }
                        .font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                    slider("Enrollment quality minimum", $enrollQuality) { FaceSettings.minEnrollQuality = $0 }
                    slider("Auto capture best-shot score", $captureQuality) { FaceSettings.autoCaptureQuality = $0 }
                    Stepper("Auto capture time limit: \(captureSeconds) s", value: $captureSeconds, in: 3...30).onChange(of: captureSeconds) { FaceSettings.autoCaptureSeconds = $0 }
                        .font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                    if engine.isRemote || engine.allows("enrollFace") {
                        Text("Gallery ID").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
                        TextField("workspace", text: $galleryId).fieldStyle().plainInput()
                            .onSubmit {
                                let trimmed = galleryId.trimmingCharacters(in: .whitespaces)
                                galleryId = trimmed.isEmpty ? "workspace" : trimmed
                                FaceSettings.galleryId = galleryId
                            }
                    }
                }
            }
            if tabs.contains(.tracker) && IdentixiaFeature.tracker.available(engine) {
                Panel(title: "Tracker", icon: "dot.viewfinder") {
                    Toggle(isOn: $reidentify) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recognize returning people").font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                            Text("A person who leaves and comes back keeps the same person id").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint)
                        }
                    }
                    .tint(IdentixiaTheme.brand).onChange(of: reidentify) { FaceSettings.reidentify = $0 }
                    slider("Same-person threshold", $reidentifyThreshold) { FaceSettings.reidentifyThreshold = $0 }
                    Stepper(value: $missed, in: 1...60) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Frames before a track ends: \(missed)").font(.subheadline).foregroundStyle(IdentixiaTheme.ink)
                            Text("A face that returns within this many frames keeps its ID").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint)
                        }
                    }
                    .onChange(of: missed) { FaceSettings.trackMaxMissedFrames = $0 }
                }
            }
            if engine.allows("getFaceAttributes") && tabs.contains(.attributes) {
                Panel(title: "Attributes", icon: "person.text.rectangle") {
                    Text("The Attributes tab requests only these. Each runs its own model" + (FaceFields.family == "mobile"
                        ? "; age, gender, and ethnicity share one network, as do headwear, glasses, facial hair, and hair."
                        : "; smile comes from the emotion model.")).font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    FieldChecks(names: FaceFields.allAttributes, key: FaceFields.attributeKey)
                    if FaceFields.family == "server" {
                        Picker("Appearance attribute method", selection: $attributeMethod) {
                            Text("Product default").tag("")
                            Text("Method 1 · one appearance network").tag("1")
                            Text("Method 2 · a network per attribute").tag("2")
                        }
                        .onChange(of: attributeMethod) { FaceFields.attributeMethod = $0 }
                    }
                }
            }
            if engine.allows("assessFaceQuality") && tabs.contains(.quality) {
                Panel(title: "Quality", icon: "wand.and.stars") {
                    Text("The Quality tab measures only these. Each measure runs its own model.").font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    if FaceFields.family == "server" {
                        Picker("Quality method", selection: $qualityMethod) {
                            Text("Method 1 · best shot, blur, exposure, eyes, occlusion, angles").tag(1)
                            Text("Method 2 · blur, brightness, noise").tag(2)
                        }
                        .onChange(of: qualityMethod) { FaceFields.qualityMethod = $0; revision += 1 }
                    }
                    FieldChecks(names: FaceFields.allQuality, key: FaceFields.qualityKey).id(revision)
                }
            }
            if engine.isRemote {
                Panel(title: "Server connection", icon: "server.rack") {
                    Text("Photos are checked for a face on this device, then sent to your Identixia server.").font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft)
                    TextField("Server execution URL", text: $server).fieldStyle().urlInput().onChange(of: server) { FaceSettings.server = $0 }
                    SecureField("Bearer token", text: $token).fieldStyle().onChange(of: token) { FaceSettings.token = $0 }
                }
            }
            Panel(title: "Product", icon: "shippingbox") {
                MetricGrid(items: [("Edition", engine.name), ("Version", engine.configuration.version), ("Platform", engine.configuration.platform),
                                   ("Mode", engine.configuration.mode.capitalized), (engine.isDesktop ? "Bundle" : "Bundle ID", engine.applicationId),
                                   ("Operations", "\(engine.operations.count)"), ("Model files", "\(engine.configuration.modelFiles.count)")])
                Text("Defaults come from the product's config.yaml. Changes here apply to this install.").font(.caption).foregroundStyle(IdentixiaTheme.inkFaint)
                SecondaryButton(title: "Restore defaults", icon: "arrow.counterclockwise", action: reset)
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, save: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
                Spacer()
                Text(fix(value.wrappedValue)).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(IdentixiaTheme.brand)
            }
            Slider(value: value, in: 0...1, step: 0.01).tint(IdentixiaTheme.brand).onChange(of: value.wrappedValue, perform: save)
        }
    }
}

/// Toggles for a field list, with Select all and Clear.
struct FieldChecks: View {
    let names: [String]
    let key: String
    @State private var on: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button("Select all") { save(names) }.buttonStyle(ChipButtonStyle())
                Button("Clear") { save([]) }.buttonStyle(ChipButtonStyle(tint: IdentixiaTheme.inkSoft))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(names, id: \.self) { name in
                    let selected = on.contains(name)
                    Button {
                        save(selected ? on.filter { $0 != name } : on + [name])
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? IdentixiaTheme.brand : IdentixiaTheme.inkFaint)
                            Text(readable(name)).foregroundStyle(IdentixiaTheme.ink)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected ? IdentixiaTheme.brand.opacity(0.07) : IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onAppear { on = FaceSettings.get(key, names) }
    }

    private func save(_ value: [String]) {
        on = value
        FaceSettings.set(key, value)
    }
}
