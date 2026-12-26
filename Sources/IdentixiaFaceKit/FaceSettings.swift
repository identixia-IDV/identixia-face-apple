import Foundation

/// Workspace settings, saved on the device under the same `ix.` keys on every platform.
public enum FaceSettings {
    public static var defaults = UserDefaults.standard

    public static func get<T>(_ key: String, _ fallback: T) -> T { defaults.object(forKey: "ix." + key) as? T ?? fallback }
    public static func set(_ key: String, _ value: Any?) { defaults.set(value, forKey: "ix." + key) }

    private static var config: ProductConfiguration { FaceEngine.shared.configuration }

    public static var threshold: Double { get { get("threshold", config.number("recognition.threshold") ?? 0.7) } set { set("threshold", newValue) } }
    public static var minimumAge: Int { get { get("minimumAge", 18) } set { set("minimumAge", newValue) } }
    public static var liveness: Double {
        get { get("liveness", FaceEngine.shared.configuration.number("liveness.threshold") ?? 0.5) }
        set { set("liveness", newValue) }
    }
    public static var bestShot: Double { get { get("bestShot", config.number("identity.autoCaptureQuality") ?? 0.6) } set { set("bestShot", newValue) } }
    public static var maxFaces: Int { get { get("maxFaces", Int(config.number("detection.maxFaces") ?? 10)) } set { set("maxFaces", newValue) } }
    public static var faceSelection: String { get { get("faceSelection", config.string("detection.faceSelection") ?? "all") } set { set("faceSelection", newValue) } }
    /// Faces narrower or shorter than this many pixels of the submitted image are dropped from results.
    public static var minFaceSize: Int { get { get("minFaceSize", Int(config.number("detection.minFaceSize") ?? 40)) } set { set("minFaceSize", newValue) } }
    public static var precision: Double { get { get("precision", config.number("detection.precision") ?? 0.5) } set { set("precision", newValue) } }
    public static var filterThreshold: Double { get { get("filterThreshold", config.number("detection.filterThreshold") ?? 0.5) } set { set("filterThreshold", newValue) } }
    public static var autoOrient: Bool { get { get("autoOrient", config.value("detection.autoOrient") as? Bool ?? true) } set { set("autoOrient", newValue) } }
    public static var topK: Int { get { get("topK", Int(config.number("identity.topK") ?? 5)) } set { set("topK", newValue) } }
    public static var autoCaptureQuality: Double { get { max(get("autoCaptureQuality", config.number("identity.autoCaptureQuality") ?? 0.6), bestShot) } set { set("autoCaptureQuality", newValue) } }
    public static var autoCaptureSeconds: Int { get { get("autoCaptureSeconds", Int(config.number("identity.autoCaptureSeconds") ?? 8)) } set { set("autoCaptureSeconds", newValue) } }
    public static var minEnrollQuality: Double { get { get("minEnrollQuality", config.number("identity.minEnrollQuality") ?? 0.4) } set { set("minEnrollQuality", newValue) } }
    public static var trackMaxMissedFrames: Int { get { get("trackMaxMissedFrames", Int(config.number("tracker.maxMissedFrames") ?? 10)) } set { set("trackMaxMissedFrames", newValue) } }
    /// Recognize a person who leaves and comes back: their new track gets the same person id.
    public static var reidentify: Bool { get { get("reidentify", config.value("tracker.reidentify") as? Bool ?? true) } set { set("reidentify", newValue) } }
    public static var reidentifyThreshold: Double { get { get("reidentifyThreshold", config.number("tracker.reidentifyThreshold") ?? 0.7) } set { set("reidentifyThreshold", newValue) } }
    /// Optional per-frame measurements of the Tracker, beyond the box and best-shot score every track gets.
    public static var trackerAttributes: [String] {
        get {
            let configured = (config.value("tracker.attributes") as? [Any])?.map { "\($0)" }.filter { $0 != "bestShot" } ?? []
            return get("trackerAttributes", configured.isEmpty ? ["headPose"] : configured)
        }
        set { set("trackerAttributes", newValue) }
    }
    public static var galleryId: String { get { get("galleryId", "workspace") } set { set("galleryId", newValue) } }
    public static var server: String {
        get { get("server", FaceEngine.shared.configuration.serverURL ?? "http://127.0.0.1:9470/execute") }
        set { set("server", newValue) }
    }
    public static var token: String { get { get("token", FaceEngine.shared.configuration.serverToken ?? "") } set { set("token", newValue) } }
    public static var names: [String: String] { get { get("names", [:]) } set { set("names", newValue) } }
    public static var thumbs: [String: String] { get { get("thumbs", [:]) } set { set("thumbs", newValue) } }

    /// Options for operations that take `faceSelection`; `FaceEngine.call` applies `minFaceSize` to the result.
    public static var faceOptions: JSONObject { ["maxFaces": maxFaces, "faceSelection": faceSelection, "minFaceSize": minFaceSize] }
    /// Options for `detectFaces`.
    public static var detectOptions: JSONObject {
        ["maxFaces": maxFaces, "precision": precision, "filterThreshold": filterThreshold, "autoOrient": autoOrient, "minFaceSize": minFaceSize]
    }

    /// Restores every setting to the product's config.yaml value, keeping the gallery, names, and server connection.
    public static func reset() {
        let keep: Set = ["names", "thumbs", "galleryId", "server", "token"]
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("ix.") && !keep.contains(String(key.dropFirst(3))) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// The attribute and quality fields the Attributes and Quality tabs request.
public enum FaceFields {
    public static let attributes: [String: [String]] = [
        "server": ["age", "gender", "ethnicity", "emotion", "smile", "glasses", "facialHair", "hairColor", "hairType", "headwear", "mask", "makeup", "occlusion"],
        "mobile": ["age", "gender", "ethnicity", "smile", "eyesOpen", "headwear", "glasses", "facialHair", "hairType", "hairColor"]]
    public static let quality: [String: [Int: [String]]] = [
        "server": [1: ["bestShot", "blurriness", "exposure", "eyesClosed", "occludedZones", "angles"], 2: ["blur", "brightness", "noise"]],
        "mobile": [1: ["headPose", "bestShot", "occludedZones"]]]

    public static var family: String { FaceEngine.shared.isRemote ? "server" : FaceEngine.shared.configuration.modelFamily }
    public static var qualityMethod: Int {
        get { family == "server" && FaceSettings.get("qualityMethod", 1) == 2 ? 2 : 1 }
        set { FaceSettings.set("qualityMethod", newValue) }
    }
    public static var allAttributes: [String] { (attributes[family] ?? []).filter { FaceEngine.shared.allowsAttribute($0) } }
    public static var allQuality: [String] { quality[family]?[qualityMethod] ?? [] }
    public static var attributeKey: String { "attributes." + family }
    public static var qualityKey: String { "quality.\(family).\(qualityMethod)" }
    public static var pickedAttributes: [String] { let on = FaceSettings.get(attributeKey, allAttributes); return allAttributes.filter(on.contains) }
    public static var pickedQuality: [String] { let on = FaceSettings.get(qualityKey, allQuality); return allQuality.filter(on.contains) }
    public static var attributeFields: [String] { pickedAttributes.map { "faces.attributes." + $0 } }
    public static var qualityFields: [String] {
        let on = pickedQuality
        if family == "mobile" { return on.map { $0 == "headPose" ? "faces.headPose" : "faces.quality." + $0 } }
        return on.count == allQuality.count ? ["faces.quality"] : on.map { "faces.quality." + $0 }
    }
    public static var attributeMethod: String {
        get { FaceSettings.get("attributeMethod", "") }
        set { FaceSettings.set("attributeMethod", newValue) }
    }
    public static var attributeOptions: JSONObject { family == "server" && !attributeMethod.isEmpty ? ["attributeMethod": Int(attributeMethod) ?? 1] : [:] }
    public static var qualityOptions: JSONObject { family == "server" ? ["qualityMethod": qualityMethod] : [:] }
}
