import Foundation
import IdentixiaFaceSDK

/// Runs Identixia requests on the SDK in this app, or on an Identixia server for combined products.
///
/// The engine reads the product's `config.yaml` and `project.json`. Requests are `ix.face/1` JSON with
/// images as `{"base64": "<jpeg>"}`; the engine turns images into named SDK parts.
public final class FaceEngine: ObservableObject {
    public static let shared = FaceEngine(configuration: .bundled())

    public let configuration: ProductConfiguration
    public let operations: [String]
    @Published public private(set) var license: JSONObject = [:]

    private let queue = DispatchQueue(label: "com.identixia.face.engine")
    private var contexts: [String: FaceSDK] = [:]
    private static let licensing = ["getMachineCode", "getLicenseStatus", "activateLicense"]
    private static let sessions = ["startSession", "submitFrame", "readSessionEvents", "getBestShot", "finishSession", "cancelSession"]

    public init(configuration: ProductConfiguration) {
        self.configuration = configuration
        var ops = configuration.operations
        // Mobile licenses are bound to the app's bundle ID; only desktop products have a machine code.
        for op in FaceEngine.licensing where !ops.contains(op) && (op != "getMachineCode" || configuration.isDesktop) { ops.append(op) }
        operations = ops
    }

    public var name: String { configuration.name }
    public var edition: String { configuration.edition }
    public var isDesktop: Bool { configuration.isDesktop }
    public var isRemote: Bool { configuration.isCombined }
    /// Server pipelines and models. Desktop products use the mobile family, the same models as phones.
    public var usesServerModels: Bool { configuration.modelFamily == "server" }
    public func has(_ operation: String) -> Bool { operations.contains(operation) }
    /// True when this product ships the operation and the active license allows it.
    public func allows(_ operation: String) -> Bool {
        guard has(operation) else { return false }
        guard isLicensed else { return true }
        let permissions = FaceJSON.object(license["permissions"])
        if let denied = permissions["deniedOperations"] as? [Any], denied.contains(where: { ($0 as? String) == operation }) { return false }
        if let allowed = permissions["operations"] as? [Any] {
            let names = allowed.compactMap { $0 as? String }
            if !names.isEmpty { return names.contains(operation) }
        }
        return true
    }
    /// True when the active license allows this named feature, such as `eyesOpen` or `appearance`.
    public func allowsFeature(_ name: String) -> Bool {
        guard isLicensed else { return true }
        let features = (FaceJSON.object(license["permissions"])["features"] as? [Any])?.compactMap { $0 as? String } ?? []
        return features.contains(name)
    }
    /// True when the active license allows this attribute name.
    public func allowsAttribute(_ name: String) -> Bool {
        guard isLicensed else { return true }
        switch name {
        case "age": return allowsFeature("demographics")
        case "gender", "ethnicity": return allowsFeature("ageEstimate")
        case "emotion": return allowsFeature("emotion")
        case "smile": return allowsFeature("smile")
        case "eyesOpen": return allowsFeature("eyesOpen")
        default: return allowsFeature("appearance")
        }
    }
    /// The bundle ID a mobile license is bound to.
    public var applicationId: String { Bundle.main.bundleIdentifier ?? "–" }

    /// Opens every pipeline this product uses so later requests do not wait for models.
    public func prepare(progress: @escaping (Double, String) -> Void = { _, _ in }) async throws {
        if isRemote {
            progress(0.35, "Connecting…")
            _ = try? await call("getLicenseStatus")
            progress(1, "Ready")
            return
        }
        let names = usesServerModels ? desktopPipelines() : FaceEngine.mobilePipelines
        for (index, name) in names.enumerated() {
            progress(Double(index) / Double(max(names.count, 1)), "Loading models \(index + 1) of \(names.count)")
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    do { _ = try self.open(name); continuation.resume() }
                    catch { continuation.resume(throwing: error) }
                }
            }
        }
        progress(1, "Ready")
    }

    private func desktopPipelines() -> [String] {
        var names = ["face.analyze.v1"]
        let recognition = Int(configuration.number("methods.recognition") ?? 4)
        if has("compareFaces") || has("verifyFace") || has("extractFaceTemplate") || has("searchFaces") || has("identifyFace") || has("enrollFace") {
            names.append("face.identity.method\(recognition).v1")
        }
        if has("detectPresentationAttack") || has("detectDeepfake") || has("assessLiveness") { names.append("face.liveness.v1") }
        if has("assessLiveness") { names.append("face.liveness.temporal.v1") }
        if has("runWorkflow") { names.append("face.onboard.method\(recognition).v1") }
        return names
    }

    /// The active liveness measurements this product's operations and models can make on each frame.
    public var livenessSignals: Set<LivenessSignal> {
        let models = configuration.modelFiles
        func model(_ part: String) -> Bool { models.contains { $0.contains(part) } }
        var signals: Set<LivenessSignal> = []
        if allows("estimateHeadPose") { signals.insert(.pose) }
        if isRemote || usesServerModels { return signals }
        if allows("getFaceAttributes") && allowsAttribute("eyesOpen") && model("eyes/eyes-m1") { signals.insert(.eyes) }
        if allows("getFaceAttributes") && allowsAttribute("smile") && model("attributes/attributes-m3") { signals.insert(.smile) }
        if allows("getFaceLandmarks") && model("landmarks/landmarks-m1") { signals.insert(.mouth) }
        return signals
    }

    // MARK: Calls

    /// Runs an operation and throws `FaceError` when the response is an error.
    @discardableResult
    public func call(_ operation: String, _ body: JSONObject = [:]) async throws -> JSONObject {
        var sent = body
        var options = FaceJSON.object(body["options"])
        let minFaceSize = FaceJSON.number(options.removeValue(forKey: "minFaceSize"))
        if body["options"] != nil { sent["options"] = options }
        let request = (["schema": "ix.face/1", "operation": operation, "input": JSONObject()] as JSONObject).merged(sent)
        let response = FaceEngine.withMinFaceSize(try await raw(request), minFaceSize ?? 0)
        if let message = response["error"] as? String { throw FaceError(message, response: response) }
        if FaceJSON.failed(response) {
            let error = FaceJSON.object(response["error"])
            throw FaceError(FaceJSON.string(error["message"]) ?? FaceJSON.string(error["code"]) ?? "The operation failed.",
                            code: FaceJSON.string(error["code"]), response: response)
        }
        if operation == "getLicenseStatus" || operation == "activateLicense" {
            let status = FaceJSON.object(response["result"])
            await MainActor.run { license = status }
        }
        return response
    }

    /// Drops faces smaller than `size` pixels from `result.faces`, and reports `face_too_small` when none is left.
    private static func withMinFaceSize(_ response: JSONObject, _ size: Double) -> JSONObject {
        var result = FaceJSON.object(response["result"])
        guard size > 0, let faces = result["faces"] as? [Any], !faces.isEmpty else { return response }
        let kept = faces.filter { face in FaceJSON.boundingBox(FaceJSON.object(face)).map { min($0.width, $0.height) >= size } ?? true }
        if kept.count == faces.count { return response }
        if kept.isEmpty {
            return ["status": "failed", "error": ["code": "face_too_small",
                    "message": "No face is at least \(Int(size)) pixels. Move closer or lower the minimum face size in Settings."] as JSONObject]
        }
        result["faces"] = kept
        if result["faceCount"] != nil { result["faceCount"] = kept.count }
        return response.merged(["result": result])
    }

    /// Sends a request as-is and returns the SDK or server response without checking it.
    public func raw(_ request: JSONObject) async throws -> JSONObject {
        let operation = FaceJSON.string(request["operation"]) ?? ""
        if isRemote && !FaceEngine.licensing.contains(operation) {
            if !FaceEngine.sessions.contains(operation), let image = firstImage(request) {
                let inspection = try await local(["schema": "ix.face/1", "operation": "detectFaces", "input": ["image": image]])
                if FaceJSON.failed(inspection) { return inspection }
                if FaceJSON.faces(inspection).isEmpty { return ["error": "No face detected on this device."] }
            }
            return try await remote(request)
        }
        return try await local(request)
    }

    /// True when the license status reports an active license.
    public var isLicensed: Bool {
        let s = license
        if let active = FaceJSON.bool(s["active"]) ?? FaceJSON.bool(s["activated"]) ?? FaceJSON.bool(s["licensed"]) { return active }
        return (FaceJSON.string(s["state"]) ?? "").range(of: "active|valid|licensed", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func firstImage(_ value: Any) -> JSONObject? {
        if let object = value as? JSONObject {
            if object["base64"] is String { return object }
            for child in object.values { if let found = firstImage(child) { return found } }
        }
        if let array = value as? [Any] { for child in array { if let found = firstImage(child) { return found } } }
        return nil
    }

    private func remote(_ request: JSONObject) async throws -> JSONObject {
        guard let url = URL(string: FaceSettings.server), ["http", "https"].contains(url.scheme ?? "") else {
            return ["error": "Use an HTTP or HTTPS server URL."]
        }
        var http = URLRequest(url: url)
        http.httpMethod = "POST"
        http.timeoutInterval = 120
        http.httpBody = try JSONSerialization.data(withJSONObject: request)
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !FaceSettings.token.isEmpty { http.setValue("Bearer " + FaceSettings.token, forHTTPHeaderField: "Authorization") }
        do {
            let (data, _) = try await URLSession.shared.data(for: http)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return ["error": "The server returned an invalid response."] }
            return object
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private func local(_ request: JSONObject) async throws -> JSONObject {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try execute(request)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    // MARK: SDK

    private var savedLicense: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Identixia", isDirectory: true).appendingPathComponent("license.txt")
    }

    private static let mobilePipelines = ["mobile.inspect.v1", "mobile.verify.v1", "mobile.pad.v1", "mobile.capture.v1"]

    /// Mobile pipelines open together. Desktop pipelines open at startup through `prepare()`.
    private func open(_ pipeline: String) throws -> FaceSDK {
        if let sdk = contexts[pipeline] { return sdk }
        let first = contexts.isEmpty
        guard let models = configuration.modelRoot else { throw FaceError("config.yaml does not name a model folder (models.path).") }
        do {
            var config: JSONObject = ["modelRoot": models.path, "licenseRef": configuration.grantFile?.path ?? ""]
            if isDesktop { config = config.merged(["threads": configuration.threads, "device": configuration.device]) }
            for name in usesServerModels ? [pipeline] : FaceEngine.mobilePipelines {
                let sdk = FaceSDK()
                try sdk.open(config: config.merged(["pipeline": name]))
                contexts[name] = sdk
            }
            if first, let key = storedLicense() { _ = ix_face_activate(key) }
        } catch {
            if first {
                contexts.values.forEach { $0.close() }
                contexts.removeAll()
            }
            throw FaceError("The SDK could not start: \(error.localizedDescription)")
        }
        guard let sdk = contexts[pipeline] else { throw FaceError("The \(pipeline) pipeline is not available.") }
        return sdk
    }

    private func storedLicense() -> String? {
        let saved = FileManager.default.fileExists(atPath: savedLicense.path) ? savedLicense : configuration.licenseFile
        return saved.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pipeline that serves an operation.
    public func pipeline(for operation: String, _ request: JSONObject = [:]) -> String {
        if usesServerModels {
            if operation == "assessLiveness", FaceJSON.object(FaceJSON.object(request["input"])["media"])["frames"] != nil { return "face.liveness.temporal.v1" }
            if ["detectPresentationAttack", "detectDeepfake", "assessLiveness"].contains(operation) { return "face.liveness.v1" }
            if ["compareFaces", "verifyFace", "extractFaceTemplate", "searchFaces", "identifyFace", "enrollFace", "listEnrollments", "removeEnrollment"].contains(operation)
                || operation.contains("Gallery") { return "face.identity.method3.v1" }
            return "face.analyze.v1"
        }
        return ["compareFaces", "verifyFace", "extractFaceTemplate"].contains(operation) ? "mobile.verify.v1"
            : operation == "detectPresentationAttack" ? "mobile.pad.v1"
            : FaceEngine.sessions.contains(operation) ? "mobile.capture.v1"
            : "mobile.inspect.v1"
    }

    private func execute(_ request: JSONObject) throws -> JSONObject {
        var parts: [String: Data] = [:]
        func collect(_ value: Any, _ preferred: String? = nil) throws -> Any {
            if var object = value as? JSONObject {
                if let encoded = object["base64"] as? String {
                    guard let bytes = Data(base64Encoded: encoded) else { throw FaceError("An image is not valid base64.") }
                    let name = preferred ?? (parts.isEmpty ? "photo" : parts.count == 1 ? "portrait" : "frame\(parts.count)")
                    parts[name] = bytes
                    return ["part": name]
                }
                for (key, item) in object {
                    if key == "frames", let frames = item as? [Any] {
                        object[key] = try frames.enumerated().map { try collect($0.element, "frame\($0.offset + 1)") }
                    } else {
                        object[key] = try collect(item, key == "probe" ? "photo" : key == "reference" ? "portrait" : preferred)
                    }
                }
                return object
            }
            if let array = value as? [Any] { return try array.map { try collect($0, preferred) } }
            return value
        }
        let prepared = try collect(request) as! JSONObject
        let operation = FaceJSON.string(prepared["operation"]) ?? ""
        let licensing = FaceEngine.licensing.contains(operation)
        let sdk = try licensing && !contexts.isEmpty ? contexts.values.first! : open(pipeline(for: operation, prepared))
        let result = try sdk.execute(request: prepared, parts: parts)
        if operation == "activateLicense", (FaceJSON.number(FaceJSON.object(result["metadata"])["status"]) ?? -1) >= 0, let key = FaceJSON.string(prepared["license"]) {
            try FileManager.default.createDirectory(at: savedLicense.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(key.utf8).write(to: savedLicense, options: .atomic)
        }
        return result
    }

    deinit { contexts.values.forEach { $0.close() } }
}
