import Foundation

/// A product's `config.yaml` and the `project.json` its build generated.
///
/// `config.yaml` is the file a deployment edits: the edition, the model folder, the license files,
/// runtime options, the server for combined products, and the active liveness policy. `project.json`
/// lists the operations and model files of the edition.
public struct ProductConfiguration {
    public var values: JSONObject
    public var project: JSONObject
    /// The folder `config.yaml` was read from; relative paths resolve against it.
    public var base: URL

    public init(values: JSONObject, project: JSONObject = [:], base: URL) {
        self.values = values
        self.project = project
        self.base = base
    }

    /// Reads `config.yaml` and `project.json` from an app bundle's resources.
    public static func bundled(_ bundle: Bundle = .main) -> ProductConfiguration {
        let base = bundle.resourceURL ?? bundle.bundleURL
        return load(from: base)
    }

    /// Reads `config.yaml` and `project.json` from a folder.
    public static func load(from folder: URL) -> ProductConfiguration {
        let yaml = (try? String(contentsOf: folder.appendingPathComponent("config.yaml"), encoding: .utf8)).map(YAML.parse) ?? [:]
        let project = (try? Data(contentsOf: folder.appendingPathComponent("project.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSONObject } ?? [:]
        return ProductConfiguration(values: yaml, project: project, base: folder)
    }

    public func value(_ path: String) -> Any? {
        var current: Any? = values
        for key in path.split(separator: ".") { current = FaceJSON.object(current)[String(key)] }
        return current
    }

    public func string(_ path: String) -> String? {
        guard let value = value(path), !(value is NSNull) else { return nil }
        if let string = value as? String { return string.isEmpty ? nil : string }
        return "\(value)"
    }

    public func number(_ path: String) -> Double? { FaceJSON.number(value(path)) ?? string(path).flatMap(Double.init) }

    public func url(_ path: String) -> URL? {
        guard let raw = string(path) else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded).standardizedFileURL
    }

    // MARK: Product

    public var name: String { string("product.name") ?? FaceJSON.string(project["name"]) ?? "Identixia Face" }
    public var edition: String { string("product.edition") ?? FaceJSON.string(project["feature"]) ?? "full" }
    public var intro: String? { FaceJSON.string(project["intro"]) }
    public var mode: String { string("product.mode") ?? FaceJSON.string(project["mode"]) ?? "standalone" }
    public var platform: String { string("product.platform") ?? "ios" }
    public var version: String { string("product.version") ?? "2.0.0" }
    public var operations: [String] { (project["operations"] as? [String]) ?? [] }
    public var modelFiles: [String] { (project["modelFiles"] as? [String]) ?? [] }

    /// Combined products find faces on the device and send requests to an Identixia server.
    public var isCombined: Bool { mode == "combined" }
    /// Desktop products run on this computer. The license is bound to the machine.
    public var isDesktop: Bool { ["macos", "windows", "linux"].contains(platform) || FaceJSON.string(project["kind"]) == "desktop" }
    /// `mobile` unless config.yaml names the server family.
    public var modelFamily: String { string("models.family") ?? "mobile" }

    // MARK: Files

    /// The model folder: `models` inside the app when the build bundled it, else `models.path`.
    public var modelRoot: URL? {
        let bundled = base.appendingPathComponent("models")
        if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("catalog.json").path) { return bundled }
        return url("models.path")
    }

    public var licenseFile: URL? { url("license.key") ?? base.appendingPathComponent("license.txt") }
    public var grantFile: URL? { url("license.grant") ?? base.appendingPathComponent("grant.json") }

    // MARK: Runtime

    public var threads: Int { Int(number("runtime.threads") ?? 2) }
    public var device: String { string("runtime.device") ?? "cpu" }
    public var serverURL: String? { string("server.url") }
    public var serverToken: String? { string("server.token") }
}

/// The YAML subset product configs use: nested maps by indentation, `- item` lists, scalars, and comments.
public enum YAML {
    public static func parse(_ text: String) -> JSONObject {
        var lines: [(indent: Int, body: String)] = []
        for raw in text.components(separatedBy: .newlines) {
            let body = stripComment(raw)
            guard !body.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let indent = body.prefix(while: { $0 == " " }).count
            lines.append((indent, body.trimmingCharacters(in: .whitespaces)))
        }
        var index = 0
        return block(&index, lines, indent: lines.first?.indent ?? 0) as? JSONObject ?? [:]
    }

    private static func block(_ index: inout Int, _ lines: [(indent: Int, body: String)], indent: Int) -> Any {
        if index < lines.count, lines[index].body.hasPrefix("- ") || lines[index].body == "-" {
            var items: [Any] = []
            while index < lines.count, lines[index].indent == indent, lines[index].body.hasPrefix("-") {
                let item = String(lines[index].body.dropFirst()).trimmingCharacters(in: .whitespaces)
                index += 1
                items.append(scalar(item))
            }
            return items
        }
        var object: JSONObject = [:]
        while index < lines.count, lines[index].indent == indent {
            let line = lines[index].body
            guard let colon = keyColon(line) else { index += 1; continue }
            let key = unquote(String(line[..<colon]).trimmingCharacters(in: .whitespaces))
            let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            index += 1
            if rest.isEmpty {
                if index < lines.count, lines[index].indent > indent {
                    object[key] = block(&index, lines, indent: lines[index].indent)
                } else if index < lines.count, lines[index].indent == indent, lines[index].body.hasPrefix("-") {
                    object[key] = block(&index, lines, indent: indent)
                } else {
                    object[key] = NSNull()
                }
            } else {
                object[key] = scalar(rest)
            }
        }
        return object
    }

    private static func keyColon(_ line: String) -> String.Index? {
        var quote: Character?
        for i in line.indices {
            let c = line[i]
            if let q = quote { if c == q { quote = nil }; continue }
            if c == "\"" || c == "'" { quote = c; continue }
            if c == ":" && (line.index(after: i) == line.endIndex || line[line.index(after: i)] == " ") { return i }
        }
        return nil
    }

    private static func stripComment(_ line: String) -> String {
        var quote: Character?
        var previous: Character = " "
        for i in line.indices {
            let c = line[i]
            if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == "#" && previous == " " {
                return String(line[..<i]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
            previous = c
        }
        return line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }

    private static func unquote(_ value: String) -> String {
        if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first { return String(value.dropFirst().dropLast()) }
        return value
    }

    static func scalar(_ raw: String) -> Any {
        if raw.hasPrefix("[") && raw.hasSuffix("]") {
            let inner = raw.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            return inner.isEmpty ? [Any]() : inner.split(separator: ",").map { scalar($0.trimmingCharacters(in: .whitespaces)) }
        }
        if raw.first == "\"" || raw.first == "'" { return unquote(raw) }
        switch raw.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        case "null", "~": return NSNull()
        default: break
        }
        if let int = Int(raw) { return int }
        if let double = Double(raw), raw.contains(".") || raw.contains("e") { return double }
        return raw
    }
}
