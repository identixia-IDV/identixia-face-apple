import CryptoKit
import Foundation
import Security

/// A person in a gallery.
public struct GalleryPerson: Identifiable, Equatable {
    public var id: String
    public var name: String
    public var photos: Int
    public var thumbnail: String?
    public var enrolledAt: Date?
}

/// A gallery person ranked for a probe face. `similarity` is the SDK's calibrated score.
public struct GalleryCandidate {
    public var person: GalleryPerson
    public var similarity: Double
    public var match: Bool
}

/// A face found in a probe photo and its candidates, best first.
public struct IdentifiedFace {
    public var faceId: String
    public var box: CGRect?
    public var candidates: [GalleryCandidate]
    public var match: GalleryCandidate? { candidates.first.flatMap { $0.match ? $0 : nil } }
}

/// What happened to each photo of an enrollment.
public struct EnrollOutcome {
    public var person: GalleryPerson?
    public var accepted: Int
    public var rejected: [String]

    public init(person: GalleryPerson?, accepted: Int, rejected: [String]) {
        self.person = person
        self.accepted = accepted
        self.rejected = rejected
    }
}

/// A 1:N gallery. Mobile products keep an encrypted gallery on the device; desktop products use the SDK's galleries,
/// and combined products a gallery on the Identixia server. Use `FaceGalleries.open()`.
public protocol FaceGallery: AnyObject {
    /// Where the gallery lives, for display.
    var location: String { get }
    var isOnDevice: Bool { get }
    func people() async throws -> [GalleryPerson]
    /// Enrolls `photos` under `name`; an existing person with the same name gains the photos.
    func enroll(name: String, photos: [FacePhoto]) async throws -> EnrollOutcome
    func identify(_ photo: FacePhoto, topK: Int, threshold: Double) async throws -> [IdentifiedFace]
    func remove(_ personId: String) async throws
    func clear() async throws
}

public enum FaceGalleries {
    public static func open() -> FaceGallery {
        let engine = FaceEngine.shared
        return engine.isRemote || engine.allows("enrollFace") ? SDKFaceGallery.shared : LocalFaceGallery.shared
    }

    /// The person a file is named after: `anna_maria-2.jpg` is "Anna Maria".
    public static func personName(_ fileName: String?) -> String {
        guard let fileName else { return "Person" }
        let raw = (fileName as NSString).deletingPathExtension
        let base = raw.replacingOccurrences(of: "[ _-]*\\(?\\d+\\)?$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[_.-]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? raw : base).split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The largest face of an enrollment photo, checked for size and quality.
    static func enrollmentFace(_ photo: FacePhoto) async -> (FacePhoto?, String?) {
        let engine = FaceEngine.shared
        let faces: [JSONObject]
        do {
            faces = FaceJSON.faces(try await engine.call("detectFaces", ["input": ["image": photo.requestImage], "options": FaceSettings.detectOptions]))
        } catch let error as FaceError {
            return (nil, error.code == "no_face" ? "no face" : error.localizedDescription)
        } catch {
            return (nil, error.localizedDescription)
        }
        guard let box = faces.compactMap(FaceJSON.boundingBox).max(by: { $0.width * $0.height < $1.width * $1.height }) else { return (nil, "no face") }
        guard let crop = photo.crop(box) else { return (nil, "the face could not be cropped") }
        if engine.allows("assessFaceQuality"),
           let r = try? await engine.call("assessFaceQuality", ["input": ["image": crop.requestImage], "options": ["faceSelection": "largest"],
                                                                 "fields": ["faces.quality.bestShot"]]),
           let quality = FaceJSON.score(FaceJSON.object(FaceJSON.faces(r).first?["quality"])["bestShot"]),
           quality < max(FaceSettings.minEnrollQuality, FaceSettings.bestShot) {
            return (nil, "quality \(Int(quality * 100))% is below \(Int(max(FaceSettings.minEnrollQuality, FaceSettings.bestShot) * 100))%")
        }
        return (crop, nil)
    }
}

/// The on-device gallery: templates and face crops, sealed with AES-GCM under a key kept in the Keychain on this device only.
public final class LocalFaceGallery: FaceGallery {
    public static let shared = LocalFaceGallery()

    private struct Record: Codable {
        var id: String
        var name: String
        var enrolledAt: Date
        var templates: [[Float]]
        var crops: [String]

        var person: GalleryPerson {
            let thumb = crops.first.flatMap { Data(base64Encoded: $0) }.flatMap { FacePhoto(data: $0, maxSide: 160, quality: 0.8) }?.base64
            return GalleryPerson(id: id, name: name, photos: crops.count, thumbnail: thumb, enrolledAt: enrolledAt)
        }
    }

    private var records: [String: Record]?
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Identixia/Gallery", isDirectory: true)
    public let location = "This device · encrypted"
    public let isOnDevice = true

    private func all() throws -> [String: Record] {
        if let records { return records }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var loaded: [String: Record] = [:]
        let key = try Vault.key()
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "ixg" {
            if let sealed = try? Data(contentsOf: file), let box = try? AES.GCM.SealedBox(combined: sealed), let plain = try? AES.GCM.open(box, using: key),
               let record = try? JSONDecoder().decode(Record.self, from: plain) {
                loaded[record.id] = record
            }
        }
        records = loaded
        return loaded
    }

    private func save(_ record: Record) throws {
        let plain = try JSONEncoder().encode(record)
        guard let sealed = try AES.GCM.seal(plain, using: Vault.key()).combined else { throw FaceError("The gallery could not be sealed.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        try sealed.write(to: folder.appendingPathComponent(record.id + ".ixg"), options: [.atomic, .completeFileProtection])
        #else
        try sealed.write(to: folder.appendingPathComponent(record.id + ".ixg"), options: .atomic)
        #endif
    }

    public func people() async throws -> [GalleryPerson] {
        try all().values.map(\.person).sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public func enroll(name: String, photos: [FacePhoto]) async throws -> EnrollOutcome {
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else { throw FaceError("Enter a name first.") }
        var current = try all()
        var record = current.values.first { $0.name.caseInsensitiveCompare(display) == .orderedSame }
            ?? Record(id: UUID().uuidString.lowercased(), name: display, enrolledAt: Date(), templates: [], crops: [])
        var rejected: [String] = []
        var accepted = 0
        for (i, photo) in photos.enumerated() {
            let label = photo.name ?? "Photo \(i + 1)"
            let (crop, reason) = await FaceGalleries.enrollmentFace(photo)
            guard let crop else { rejected.append("\(label): \(reason ?? "rejected")"); continue }
            do {
                record.templates.append(try await template(crop, role: "enrollment"))
                record.crops.append(crop.base64)
                accepted += 1
            } catch {
                rejected.append("\(label): \(error.localizedDescription)")
            }
        }
        guard accepted > 0 else { return EnrollOutcome(person: nil, accepted: 0, rejected: rejected) }
        current[record.id] = record
        records = current
        try save(record)
        return EnrollOutcome(person: record.person, accepted: accepted, rejected: rejected)
    }

    public func identify(_ photo: FacePhoto, topK: Int = FaceSettings.topK, threshold: Double = FaceSettings.threshold) async throws -> [IdentifiedFace] {
        let gallery = try all()
        guard !gallery.isEmpty else { throw FaceError("The gallery is empty. Enroll people first.") }
        let faces = FaceJSON.faces(try await FaceEngine.shared.call("detectFaces", ["input": ["image": photo.requestImage], "options": FaceSettings.detectOptions]))
        var identified: [IdentifiedFace] = []
        for (i, face) in faces.enumerated() {
            guard let box = FaceJSON.boundingBox(face), let crop = photo.crop(box) else { continue }
            let probe = try await template(crop, role: "probe")
            let ranked = gallery.values.compactMap { r -> (Record, Int, Double)? in
                guard let best = r.templates.indices.max(by: { cosine(probe, r.templates[$0]) < cosine(probe, r.templates[$1]) }) else { return nil }
                return (r, best, cosine(probe, r.templates[best]))
            }.sorted { $0.2 > $1.2 }.prefix(topK)
            var candidates: [GalleryCandidate] = []
            for (record, best, _) in ranked {
                let score = try await compare(crop, record.crops[best])
                candidates.append(GalleryCandidate(person: record.person, similarity: score, match: score >= threshold))
            }
            identified.append(IdentifiedFace(faceId: FaceJSON.string(face["faceId"]) ?? "f\(i + 1)", box: box,
                                             candidates: candidates.sorted { $0.similarity > $1.similarity }))
        }
        return identified
    }

    public func remove(_ personId: String) async throws {
        var current = try all()
        current.removeValue(forKey: personId)
        records = current
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(personId + ".ixg"))
    }

    public func clear() async throws {
        records = [:]
        try? FileManager.default.removeItem(at: folder)
    }

    private func template(_ crop: FacePhoto, role: String) async throws -> [Float] {
        let r = try await FaceEngine.shared.call("extractFaceTemplate", ["input": ["subject": ["image": crop.requestImage]],
                                                                         "options": ["role": role, "purpose": "identity.gallery"]])
        let result = FaceJSON.object(r["result"])
        var values = FaceJSON.array(FaceJSON.object(result["template"])["values"])
        if values.isEmpty { values = FaceJSON.array(result["values"]) }
        guard !values.isEmpty else { throw FaceError("The SDK returned no template.") }
        return values.map { Float(FaceJSON.number($0) ?? 0) }
    }

    private func compare(_ probe: FacePhoto, _ enrolled: String) async throws -> Double {
        let r = try await FaceEngine.shared.call("compareFaces", ["input": ["probe": ["subject": ["image": probe.requestImage]],
                                                                            "reference": ["subject": ["image": ["base64": enrolled]]]],
                                                                  "options": ["faceSelection": "largest"]])
        return FaceJSON.score(FaceJSON.object(r["result"])["similarityScore"]) ?? 0
    }

    private func cosine(_ a: [Float], _ b: [Float]) -> Double {
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<min(a.count, b.count) {
            dot += Double(a[i] * b[i]); na += Double(a[i] * a[i]); nb += Double(b[i] * b[i])
        }
        return na == 0 || nb == 0 ? 0 : dot / (na.squareRoot() * nb.squareRoot())
    }
}

/// A 256-bit key in the Keychain, readable only on this device after it was first unlocked.
enum Vault {
    private static let account = "com.identixia.gallery"

    static func key() throws -> SymmetricKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account, kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw FaceError("The gallery key could not be stored (\(status)).") }
        return key
    }
}

/// A gallery run by the SDK on desktop or by the Identixia server, named by `FaceSettings.galleryId`.
/// Names and thumbnails are kept on this device.
public final class SDKFaceGallery: FaceGallery {
    public static let shared = SDKFaceGallery()
    private let engine = FaceEngine.shared
    public var location: String { (engine.isRemote ? "Server gallery " : "Gallery ") + FaceSettings.galleryId }
    public let isOnDevice = false

    private func ensure() async throws {
        let id = FaceSettings.galleryId
        do {
            try await engine.call("getGalleryStatus", ["input": ["galleryId": id]])
        } catch let error as FaceError where error.code == "not_found" {
            try await engine.call("createGallery", ["input": ["galleryId": id], "idempotencyKey": "create-" + id])
        }
    }

    private func enrollments() async throws -> [JSONObject] {
        try await ensure()
        let r = try await engine.call("listEnrollments", ["input": ["galleryId": FaceSettings.galleryId, "limit": 1000] as JSONObject])
        return FaceJSON.array(FaceJSON.object(r["result"])["items"]).map(FaceJSON.object)
    }

    public func people() async throws -> [GalleryPerson] {
        let names = FaceSettings.names, thumbs = FaceSettings.thumbs
        return Dictionary(grouping: try await enrollments(), by: { FaceJSON.string($0["subjectId"]) ?? "" })
            .filter { !$0.key.isEmpty }
            .map { GalleryPerson(id: $0.key, name: names[$0.key] ?? $0.key, photos: $0.value.count, thumbnail: thumbs[$0.key], enrolledAt: nil) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public func enroll(name: String, photos: [FacePhoto]) async throws -> EnrollOutcome {
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else { throw FaceError("Enter a name first.") }
        try await ensure()
        let subject = FaceSettings.names.first { $0.value.caseInsensitiveCompare(display) == .orderedSame }?.key ?? slug(display)
        var rejected: [String] = []
        var accepted = 0
        var thumbnail: String?
        for (i, photo) in photos.enumerated() {
            let label = photo.name ?? "Photo \(i + 1)"
            let (crop, reason) = await FaceGalleries.enrollmentFace(photo)
            guard let crop else { rejected.append("\(label): \(reason ?? "rejected")"); continue }
            do {
                try await engine.call("enrollFace", ["input": ["galleryId": FaceSettings.galleryId, "subjectId": subject,
                                                               "source": ["subject": ["image": crop.requestImage]]] as JSONObject,
                                                     "idempotencyKey": "enroll-" + UUID().uuidString])
                accepted += 1
                thumbnail = thumbnail ?? crop.thumbnail()
            } catch {
                rejected.append("\(label): \(error.localizedDescription)")
            }
        }
        guard accepted > 0 else { return EnrollOutcome(person: nil, accepted: 0, rejected: rejected) }
        FaceSettings.names[subject] = display
        if FaceSettings.thumbs[subject] == nil, let thumbnail { FaceSettings.thumbs[subject] = thumbnail }
        return EnrollOutcome(person: try await people().first { $0.id == subject }, accepted: accepted, rejected: rejected)
    }

    public func identify(_ photo: FacePhoto, topK: Int = FaceSettings.topK, threshold: Double = FaceSettings.threshold) async throws -> [IdentifiedFace] {
        let people = Dictionary(uniqueKeysWithValues: try await self.people().map { ($0.id, $0) })
        guard !people.isEmpty else { throw FaceError("The gallery is empty. Enroll people first.") }
        let op = engine.allows("identifyFace") ? "identifyFace" : "searchFaces"
        let r = try await engine.call(op, ["input": ["probe": ["subject": ["image": photo.requestImage]], "galleryId": FaceSettings.galleryId] as JSONObject,
                                           "options": FaceSettings.faceOptions.merged(["topK": topK, "rankBy": "similarity", "policy": "verify.selfie.v1", "threshold": threshold])])
        return FaceJSON.faces(r).enumerated().map { i, face in
            var seen = Set<String>()
            let candidates: [GalleryCandidate] = FaceJSON.array(face["candidates"]).map(FaceJSON.object).compactMap { c in
                guard let person = people[FaceJSON.string(c["subjectId"]) ?? ""], seen.insert(person.id).inserted else { return nil }
                let score = FaceJSON.score(c["similarityScore"]) ?? 0
                return GalleryCandidate(person: person, similarity: score, match: score >= threshold)
            }
            return IdentifiedFace(faceId: FaceJSON.string(face["faceId"]) ?? "f\(i + 1)", box: FaceJSON.boundingBox(face), candidates: candidates)
        }
    }

    public func remove(_ personId: String) async throws {
        for item in try await enrollments() where FaceJSON.string(item["subjectId"]) == personId {
            try await engine.call("removeEnrollment", ["input": ["galleryId": FaceSettings.galleryId, "templateId": FaceJSON.string(item["templateId"]) ?? ""],
                                                       "idempotencyKey": "remove-" + UUID().uuidString])
        }
        FaceSettings.names.removeValue(forKey: personId)
        FaceSettings.thumbs.removeValue(forKey: personId)
    }

    public func clear() async throws {
        let id = FaceSettings.galleryId
        _ = try? await engine.call("deleteGallery", ["input": ["galleryId": id, "confirmId": id], "idempotencyKey": "delete-" + UUID().uuidString])
        FaceSettings.names = [:]
        FaceSettings.thumbs = [:]
    }

    private func slug(_ name: String) -> String {
        let base = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (base.isEmpty ? "person" : base) + "-" + UUID().uuidString.prefix(6).lowercased()
    }
}
