import AVFoundation
import IdentixiaFaceKit
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Value helpers

typealias JSON = JSONObject
func dict(_ value: Any?) -> JSON { FaceJSON.object(value) }
func list(_ value: Any?) -> [Any] { FaceJSON.array(value) }
func text(_ value: Any?) -> String? { FaceJSON.string(value) }
func number(_ value: Any?) -> Double? { FaceJSON.number(value) }
func scoreOf(_ value: Any?) -> Double? { FaceJSON.score(value) }
func boxOf(_ face: JSON) -> CGRect? { FaceJSON.boundingBox(face) }
func faceColor(_ index: Int) -> Color { IdentixiaTheme.faceColor(index) }
func pct(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0 * 100) } ?? "–" }
func fix(_ v: Double?, _ digits: Int = 2) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "–" }
func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }

/// Refuses a photo whose largest face is below the best-shot threshold.
func requireBestShot(_ photo: FacePhoto, label: String = "This photo") async throws {
    guard FaceEngine.shared.allows("assessFaceQuality") else { return }
    let r = try await FaceEngine.shared.call("assessFaceQuality", ["input": ["media": ["image": photo.requestImage]],
                                                                "options": ["faceSelection": "largest"], "fields": ["faces.quality.bestShot"]])
    let score = FaceJSON.score(FaceJSON.object(FaceJSON.faces(r).first?["quality"])["bestShot"])
    guard let score else { throw FaceError("\(label) needs a clear face.") }
    if score < FaceSettings.bestShot {
        throw FaceError("\(label): best shot \(pct(score)) is below the \(pct(FaceSettings.bestShot)) threshold.")
    }
}

func readable(_ key: String) -> String {
    var out = ""
    let chars = Array(key)
    for (i, ch) in chars.enumerated() {
        if ch.isUppercase && i > 0 && (chars[i - 1].isLowercase || (i + 1 < chars.count && chars[i + 1].isLowercase)) { out.append(" ") }
        out.append(ch)
    }
    return out.prefix(1).uppercased() + out.dropFirst()
}

func valueText(_ value: Any?) -> String {
    guard let value, !(value is NSNull) else { return "–" }
    if let flag = FaceJSON.bool(value) { return flag ? "Yes" : "No" }
    if let n = number(value) { return n == n.rounded() && abs(n) < 1e9 ? String(Int(n)) : String(format: "%.2f", n) }
    if let object = value as? JSON {
        if let inner = object["value"] {
            let score = number(object["score"]) ?? number(object["openness"])
            return valueText(inner) + (score.map { " · " + pct($0) } ?? "")
        }
        return object.keys.sorted().map { readable($0) + " " + valueText(object[$0]) }.joined(separator: ", ")
    }
    if let array = value as? [Any] { return array.map { valueText($0) }.joined(separator: ", ") }
    return String(describing: value).replacingOccurrences(of: "_", with: " ").capitalized
}

extension FacePhoto {
    var image: Image { Image(decorative: picture, scale: 1) }
}

// MARK: - Result blocks

enum Verdict { case pass, fail, warn }

/// One piece of a result. Screens build a list of blocks; `BlockList` renders them.
indirect enum Block {
    case note(String)
    case error(FaceError)
    case verdict(Verdict, String, String?, String?)
    case metrics([(String, String)])
    case bar(Double, Double?)
    case face(String, Color, String?, [Block])
    case table([String], [[String]])
    case json(Any)
}

struct BlockList: View {
    let blocks: [Block]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block) }
        }
    }
}

struct BlockView: View {
    let block: Block
    var body: some View {
        switch block {
        case .note(let message):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(IdentixiaTheme.brand)
                Text(message).font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        case .error(let error):
            VStack(alignment: .leading, spacing: 10) {
                VerdictView(kind: .fail, title: "Something went wrong", detail: error.localizedDescription, big: nil)
                if let response = error.response { JSONSection(value: response) }
            }
        case .verdict(let kind, let title, let detail, let big):
            VerdictView(kind: kind, title: title, detail: detail, big: big)
        case .metrics(let items):
            MetricGrid(items: items)
        case .bar(let value, let threshold):
            ScoreBar(value: value, threshold: threshold)
        case .face(let title, let color, let chip, let children):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color).frame(width: 14, height: 14)
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink)
                    Spacer()
                    if let chip {
                        Text(chip).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                            .padding(.horizontal, 10).padding(.vertical, 4).background(color.opacity(0.1), in: Capsule())
                    }
                }
                BlockList(blocks: children)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .table(let headers, let rows):
            TableView(headers: headers, rows: rows)
        case .json(let value):
            JSONSection(value: value)
        }
    }
}

struct VerdictView: View {
    let kind: Verdict
    let title: String
    let detail: String?
    let big: String?
    var body: some View {
        let (color, background, icon): (Color, Color, String) = switch kind {
        case .pass: (IdentixiaTheme.pass, IdentixiaTheme.passBackground, "checkmark.seal.fill")
        case .fail: (IdentixiaTheme.fail, IdentixiaTheme.failBackground, "xmark.octagon.fill")
        case .warn: (IdentixiaTheme.warn, IdentixiaTheme.warnBackground, "exclamationmark.triangle.fill")
        }
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(color, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(IdentixiaTheme.ink)
                if let detail { Text(detail).font(.footnote).foregroundStyle(IdentixiaTheme.inkSoft).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            if let big { Text(big).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(color) }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct MetricGrid: View {
    let items: [(String, String)]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.0.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.6).foregroundStyle(IdentixiaTheme.inkFaint)
                    Text(item.1).font(.system(size: 15, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink).lineLimit(2)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(IdentixiaTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(IdentixiaTheme.line))
            }
        }
    }
}

struct ScoreBar: View {
    let value: Double
    var threshold: Double? = nil
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(IdentixiaTheme.line)
                Capsule().fill(IdentixiaTheme.gradient).frame(width: max(8, geo.size.width * min(1, max(0, value))))
                if let threshold {
                    Rectangle().fill(IdentixiaTheme.ink.opacity(0.55)).frame(width: 2, height: 16)
                        .offset(x: geo.size.width * min(1, max(0, threshold)) - 1)
                }
            }
        }
        .frame(height: 8)
        .padding(.vertical, 4)
    }
}

struct TableView: View {
    let headers: [String]
    let rows: [[String]]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
            if !headers.isEmpty {
                GridRow { ForEach(headers, id: \.self) { Text($0.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.5).foregroundStyle(IdentixiaTheme.inkFaint) } }
                Divider()
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text($0.element).font(.subheadline).foregroundStyle(IdentixiaTheme.ink) } }
            }
        }
    }
}

struct CodeBlock: View {
    let text: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(hex: 0xCFE0FF)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(IdentixiaTheme.night, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct JSONSection: View {
    let value: Any
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "curlybraces").font(.system(size: 13, weight: .semibold))
                    Text(open ? "Hide response JSON" : "Show response JSON").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0)).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(IdentixiaTheme.brand)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { CodeBlock(text: FaceJSON.pretty(value)) }
        }
    }
}

// MARK: - Layout

struct Panel<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    @ViewBuilder let content: Content
    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(IdentixiaTheme.ink).padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 14) { content }.card(padding: 16, radius: 24)
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                HStack(spacing: 8) {
                    if let icon { Image(systemName: icon).foregroundStyle(IdentixiaTheme.brand) }
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(IdentixiaTheme.ink)
                }
            }
            content
        }
        .card()
        #endif
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = nil
    var busy = false
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white).controlSize(.small) } else if let icon { Image(systemName: icon) }
                Text(busy ? "Processing…" : title)
            }
        }
        .buttonStyle(PrimaryButtonStyle()).disabled(busy || !enabled)
    }
}

struct SecondaryButton: View {
    let title: String
    var icon: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
        }
        .buttonStyle(SecondaryButtonStyle())
    }
}

// MARK: - Photos

struct Mark {
    var box: CGRect
    var label: String? = nil
    var color: Color
    var points: [CGPoint] = []
}

/// Five upright frames sampled evenly from a video.
enum VideoFrames {
    static func sample(_ url: URL, count: Int = 5) async throws -> [FacePhoto] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let seconds = max(duration.seconds.isFinite ? duration.seconds : 0, 0.2)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        var photos: [FacePhoto] = []
        for i in 0..<count {
            let time = CMTime(seconds: seconds * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            let image = try generator.copyCGImage(at: time, actualTime: nil)
            guard let photo = FacePhoto(image: image) else { throw FaceError("A video frame could not be read.") }
            photos.append(photo)
        }
        return photos
    }
}

func pastePhotos() -> [FacePhoto] {
    #if os(iOS)
    if let image = UIPasteboard.general.image, let data = image.jpegData(compressionQuality: 0.92), let photo = FacePhoto(data: data) { return [photo] }
    if let data = UIPasteboard.general.data(forPasteboardType: UTType.image.identifier), let photo = FacePhoto(data: data) { return [photo] }
    #else
    if let image = NSImage(pasteboard: .general), let data = image.tiffRepresentation, let photo = FacePhoto(data: data) { return [photo] }
    #endif
    return []
}

/// Drop or paste a video; five frames are sampled from the clip.
struct VideoDrop: View {
    let photo: FacePhoto?
    let onVideo: (URL) -> Void
    @State private var dropping = false
    @State private var pasteFailed = false
    var body: some View {
        Group {
            if let photo {
                photo.image.resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 140)
            } else {
                Text("Drop a video here, or tap to paste one.").font(.subheadline).foregroundStyle(IdentixiaTheme.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 88)
        .background(IdentixiaTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(dropping ? IdentixiaTheme.brand : IdentixiaTheme.line, style: StrokeStyle(lineWidth: dropping ? 2 : 1.2, dash: photo == nil ? [6, 5] : [])))
        .onDrop(of: [.movie, .mpeg4Movie, .quickTimeMovie, .fileURL], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            Task {
                if let url = await videoURL(provider) { await MainActor.run { onVideo(url) } }
            }
            return true
        }
        .onTapGesture { pasteVideo() }
        .alert("Copy a video, then paste it.", isPresented: $pasteFailed) { Button("OK", role: .cancel) {} }
    }

    private func pasteVideo() {
        #if os(macOS)
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        #else
        let urls = [UIPasteboard.general.url].compactMap { $0 }
        #endif
        if let url = urls.first(where: { ["mov", "mp4", "m4v", "avi"].contains($0.pathExtension.lowercased()) }) { onVideo(url) }
        else { pasteFailed = true }
    }
}

private func videoURL(_ provider: NSItemProvider) async -> URL? {
    for type in [UTType.movie, .mpeg4Movie, .quickTimeMovie, .fileURL] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
        let url: URL? = await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = item as? URL { done.resume(returning: url) }
                else if let data = item as? Data { done.resume(returning: URL(dataRepresentation: data, relativeTo: nil)) }
                else { done.resume(returning: nil) }
            }
        }
        if let url { return url }
    }
    return nil
}

/// A photo with face boxes, landmarks, and labels drawn on it. Drop or paste a photo when `onPick` is set.
struct PhotoStage: View {
    let photo: FacePhoto?
    var marks: [Mark] = []
    let hint: String
    var icon = "person.crop.rectangle"
    var compact = false
    var limit = 1
    var onPick: (([FacePhoto]) -> Void)? = nil
    @State private var dropping = false
    var body: some View {
        Group {
            if let photo {
                photo.image.resizable().aspectRatio(contentMode: .fit)
                    .overlay(GeometryReader { geo in
                        Canvas { context, size in
                            let scale = size.width / photo.size.width
                            let line = max(2, size.width / 300)
                            for item in marks {
                                let rect = CGRect(x: item.box.minX * scale, y: item.box.minY * scale, width: item.box.width * scale, height: item.box.height * scale)
                                context.stroke(Path(roundedRect: rect, cornerRadius: line * 3), with: .color(item.color), lineWidth: line)
                                for point in item.points {
                                    let dot = CGRect(x: point.x * scale - line, y: point.y * scale - line, width: line * 2, height: line * 2)
                                    context.fill(Path(ellipseIn: dot), with: .color(.white))
                                    context.stroke(Path(ellipseIn: dot), with: .color(item.color), lineWidth: line / 2)
                                }
                                if let label = item.label {
                                    let resolved = context.resolve(Text(label).font(.system(size: 12, weight: .semibold)).foregroundColor(.white))
                                    let measured = resolved.measure(in: CGSize(width: 400, height: 40))
                                    let width = measured.width + 12
                                    let x = max(0, min(rect.minX - line / 2, size.width - width))
                                    let y = rect.minY - measured.height - 8 >= 0 ? rect.minY - measured.height - 8 : min(rect.maxY + 4, size.height - measured.height - 6)
                                    let tag = CGRect(x: x, y: y, width: width, height: measured.height + 6)
                                    context.fill(Path(roundedRect: tag, cornerRadius: 6), with: .color(item.color))
                                    context.draw(resolved, at: CGPoint(x: tag.minX + 6, y: tag.minY + 3), anchor: .topLeading)
                                }
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    })
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: compact ? 240 : 440)
            } else {
                #if os(iOS)
                if let onPick {
                    PhotoButton(title: hint, limit: limit, label: AnyView(empty(tap: true)), onPick: onPick)
                } else {
                    empty(tap: false)
                }
                #else
                empty(tap: false)
                #endif
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xF1F6FF), Color(hex: 0xE6F4FF)], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(dropping ? IdentixiaTheme.brand : IdentixiaTheme.brand.opacity(0.18), style: StrokeStyle(lineWidth: dropping ? 2 : 1.2, dash: photo == nil ? [6, 5] : [])))
        .onDrop(of: [.image, .fileURL], isTargeted: $dropping) { providers in
            guard let onPick else { return false }
            Task {
                var photos: [FacePhoto] = []
                for provider in providers.prefix(limit) {
                    if let data = await providerData(provider), let photo = FacePhoto(data: data) { photos.append(photo) }
                }
                if !photos.isEmpty { await MainActor.run { onPick(photos) } }
            }
            return true
        }
    }

    private func empty(tap: Bool) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(IdentixiaTheme.surface)
                    .frame(width: 76, height: 76).shadow(color: IdentixiaTheme.brand.opacity(0.18), radius: 14, y: 6)
                Image(systemName: icon).font(.system(size: 30, weight: .regular)).foregroundStyle(IdentixiaTheme.markGradient)
            }
            Text(hint).font(compact ? .footnote : .subheadline).foregroundStyle(IdentixiaTheme.inkSoft).multilineTextAlignment(.center)
            if tap {
                Label(compact ? "Add photo" : "Tap to take or choose a photo", systemImage: "camera.fill")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(IdentixiaTheme.gradient, in: Capsule())
            } else if onPick != nil {
                Text("Drop or paste a photo.").font(.footnote).foregroundStyle(IdentixiaTheme.inkFaint)
            }
        }
        .padding(compact ? 12 : 24).frame(maxWidth: .infinity, minHeight: compact ? 200 : 230)
        .contentShape(Rectangle())
    }
}

private func providerData(_ provider: NSItemProvider) async -> Data? {
    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        return await withCheckedContinuation { done in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in done.resume(returning: data) }
        }
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        let url: URL? = await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL { done.resume(returning: url) }
                else if let data = item as? Data { done.resume(returning: URL(dataRepresentation: data, relativeTo: nil)) }
                else { done.resume(returning: nil) }
            }
        }
        guard let url else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }
    return nil
}

/// An image the person chose, loaded only when needed, with its file name when it came from a file.
struct PickedImage {
    var name: String?
    let load: () async -> Data?
}

/// Picks one photo, or up to `limit`, from the camera, the photo library, or files, and hands them over upright and downscaled.
struct PhotoButton: View {
    let title: String
    var icon = "photo.on.rectangle.angled"
    var limit = 1
    var label: AnyView? = nil
    let onPick: ([FacePhoto]) -> Void
    @State private var failed = false

    var body: some View {
        PhotoSourceButton(title: title, icon: icon, limit: limit, label: label) { picked in
            Task {
                var photos: [FacePhoto] = []
                for item in picked {
                    if let data = await item.load(), var photo = FacePhoto(data: data) {
                        photo.name = item.name
                        photos.append(photo)
                    }
                }
                if photos.count == picked.count { onPick(photos) } else { failed = true }
            }
        }
        .alert("This file is not an image the app can read.", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }
}

/// Offers the camera, the photo library, and files, and hands over at most `limit` chosen images without decoding them.
struct PhotoSourceButton: View {
    let title: String
    var icon = "photo.on.rectangle.angled"
    var limit = 1
    var label: AnyView? = nil
    let onPick: ([PickedImage]) -> Void
    @State private var importing = false
    @State private var pasteFailed = false
    #if os(iOS)
    @State private var library = false
    @State private var camera = false
    @State private var items: [PhotosPickerItem] = []
    #endif

    var body: some View {
        Menu {
            #if os(iOS)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label("Take photo", systemImage: "camera") }
            }
            Button { library = true } label: { Label("Photo library", systemImage: "photo.on.rectangle") }
            #endif
            Button { importing = true } label: { Label("Files", systemImage: "folder") }
            Button {
                let pasted = pastePhotos()
                if pasted.isEmpty { pasteFailed = true }
                else { onPick(pasted.prefix(limit).map { photo in PickedImage(name: photo.name) { photo.jpeg } }) }
            } label: { Label("Paste", systemImage: "doc.on.clipboard") }
        } label: {
            if let label {
                label
            } else {
                HStack(spacing: 8) { Image(systemName: icon); Text(title).lineLimit(1).minimumScaleFactor(0.75) }
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(IdentixiaTheme.brand)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(IdentixiaTheme.brand.opacity(0.08), in: Capsule())
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .alert("Copy a photo, then paste it.", isPresented: $pasteFailed) { Button("OK", role: .cancel) {} }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: limit > 1) { result in
            guard let urls = try? result.get(), !urls.isEmpty else { return }
            onPick(urls.prefix(limit).map { url in
                PickedImage(name: url.deletingPathExtension().lastPathComponent) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }
            })
        }
        #if os(iOS)
        .photosPicker(isPresented: $library, selection: $items, maxSelectionCount: limit, matching: .images)
        .onChange(of: items) { picked in
            guard !picked.isEmpty else { return }
            items = []
            onPick(picked.map { item in PickedImage(name: nil) { try? await item.loadTransferable(type: Data.self) } })
        }
        .fullScreenCover(isPresented: $camera) {
            CameraCapture { data in
                camera = false
                if let data { onPick([PickedImage(name: nil) { data }]) }
            }
            .ignoresSafeArea()
        }
        #endif
    }
}

#if os(iOS)
/// The system camera, returning a JPEG of the photo taken, or nil when cancelled.
struct CameraCapture: UIViewControllerRepresentable {
    let done: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = UIImagePickerController.isCameraDeviceAvailable(.front) ? .front : .rear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (Data?) -> Void
        init(_ done: @escaping (Data?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.92))
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
#endif

/// Runs `work`, shows progress, and turns a thrown error into an error block.
@MainActor
func perform(_ busy: Binding<Bool>, _ output: Binding<[Block]>, _ work: @escaping () async throws -> [Block]) {
    busy.wrappedValue = true
    output.wrappedValue = [.note("Running on the Identixia engine…")]
    Task {
        do { output.wrappedValue = try await work() }
        catch let error as FaceError { output.wrappedValue = [.error(error)] }
        catch { output.wrappedValue = [.error(FaceError(error.localizedDescription))] }
        busy.wrappedValue = false
        feedback(output.wrappedValue)
    }
}

/// A haptic that matches the first verdict in a result.
@MainActor
func feedback(_ blocks: [Block]) {
    #if os(iOS)
    let kind: UINotificationFeedbackGenerator.FeedbackType? = blocks.lazy.compactMap { block -> UINotificationFeedbackGenerator.FeedbackType? in
        switch block {
        case .error: .error
        case .verdict(.pass, _, _, _): .success
        case .verdict(.fail, _, _, _): .error
        case .verdict(.warn, _, _, _): .warning
        default: nil
        }
    }.first
    if let kind { UINotificationFeedbackGenerator().notificationOccurred(kind) }
    #endif
}
