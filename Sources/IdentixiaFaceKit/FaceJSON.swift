import CoreGraphics
import Foundation

/// A JSON object as the SDK and the Identixia server return it.
public typealias JSONObject = [String: Any]

/// Readers for SDK responses, which are plain `JSONSerialization` values.
public enum FaceJSON {
    public static func object(_ value: Any?) -> JSONObject { value as? JSONObject ?? [:] }
    public static func array(_ value: Any?) -> [Any] { value as? [Any] ?? [] }
    public static func string(_ value: Any?) -> String? { value as? String }

    public static func isBool(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    public static func bool(_ value: Any?) -> Bool? { isBool(value) ? (value as! NSNumber).boolValue : nil }

    public static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, !isBool(n) else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    /// A score is either a number or an object with a numeric `value`.
    public static func score(_ value: Any?) -> Double? { number(value) ?? number(object(value)["value"]) }

    /// True when the response carries an error or a negative `metadata.status`.
    public static func failed(_ response: JSONObject) -> Bool {
        if let error = response["error"], !(error is NSNull) { return true }
        return (number(object(response["metadata"])["status"]) ?? 0) < 0
    }

    public static func boundingBox(_ face: JSONObject) -> CGRect? {
        let b = object(face["boundingBox"])
        guard let x = number(b["x"]), let y = number(b["y"]), let w = number(b["width"]), let h = number(b["height"]) else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public static func faces(_ response: JSONObject) -> [JSONObject] { array(object(response["result"])["faces"]).map(object) }

    public static func pretty(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]) else {
            return String(describing: value)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

extension Dictionary where Key == String, Value == Any {
    /// This object with `other`'s keys added or replaced.
    public func merged(_ other: JSONObject) -> JSONObject { merging(other) { _, new in new } }
}

/// An SDK or server error, with the response that carried it.
public struct FaceError: LocalizedError {
    public let message: String
    public var code: String?
    public var response: JSONObject?

    public init(_ message: String, code: String? = nil, response: JSONObject? = nil) {
        self.message = message
        self.code = code
        self.response = response
    }

    public var errorDescription: String? {
        switch code {
        case "no_face": "No face was found in the photo."
        case "sdk_not_licensed", "not_activated": "The license is not active on this device. Activate one from the License tab."
        default: message
        }
    }
}
