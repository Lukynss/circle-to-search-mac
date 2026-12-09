import AppKit
import Vision

/// On-device text recognition for the "Copy text" action. Nothing leaves the Mac.
enum TextRecognizer {
    private static let queue = DispatchQueue(label: "local.circletosearch.ocr", qos: .userInitiated)

    static func recognize(_ image: CGImage, completion: @escaping (String) -> Void) {
        queue.async {
            let text = read(image)
            DispatchQueue.main.async { completion(text) }
        }
    }

    static func warmUp() {
        queue.async {
            guard let context = CGContext(data: nil, width: 240, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 80))
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "Warm up", attributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 20, y: 26)
            CTLineDraw(line, context)
            if let image = context.makeImage() { _ = read(image) }
        }
    }

    private static func read(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Recent questions so past answers can be reopened and continued.
/// Supports optional disk persistence under ~/Library/Application Support/CircleToSearch.
final class HistoryStore {
    struct StoredMessage: Codable {
        let isUser: Bool
        let text: String
    }

    struct Entry {
        let id: UUID
        var date: Date
        var messages: [ResultModel.Message]
        let image: Data
        var providerRaw: String
        var model: String

        var title: String {
            let firstText = messages.first(where: { !$0.isUser && !$0.text.isEmpty })?.text
                ?? messages.first(where: { $0.isUser && !$0.text.isEmpty })?.text
                ?? "Untitled"
            let line = firstText.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled"
            let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            return plain.count > 48 ? String(plain.prefix(47)) + "…" : plain
        }
    }

    private struct DiskEntry: Codable {
        let id: UUID
        let date: Date
        let messages: [StoredMessage]
        let providerRaw: String
        let model: String
    }

    static let shared = HistoryStore()
    private static let limit = 24

    private(set) var entries: [Entry] = []
    private let storageDirectory: URL?

    init(storageDirectory: URL? = HistoryStore.defaultStorageDirectory()) {
        self.storageDirectory = storageDirectory
        if AppSettings.shared.persistHistory { loadFromDisk() }
    }

    private static func defaultStorageDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CircleToSearch/history", isDirectory: true)
    }

    func save(id: UUID, messages: [ResultModel.Message], image: Data,
              provider: AIProvider = AppSettings.shared.provider,
              model: String = AppSettings.shared.model) {
        guard messages.contains(where: { !$0.isUser && !$0.text.isEmpty }) else { return }
        entries.removeAll { $0.id == id }
        entries.insert(Entry(id: id, date: Date(), messages: messages, image: image,
                             providerRaw: provider.rawValue, model: model), at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
        if AppSettings.shared.persistHistory {
            persistToDisk()
        }
    }

    func search(_ query: String) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { entry in
            entry.messages.contains { $0.text.lowercased().contains(q) }
        }
    }

    func clear() {
        entries.removeAll()
        if let dir = storageDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func persistToDisk() {
        guard let dir = storageDirectory else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let diskEntries = entries.map { entry in
            DiskEntry(
                id: entry.id,
                date: entry.date,
                messages: entry.messages.map { StoredMessage(isUser: $0.isUser, text: $0.text) },
                providerRaw: entry.providerRaw,
                model: entry.model
            )
        }
        if let json = try? JSONEncoder().encode(diskEntries) {
            try? json.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
        }
        let validIDs = Set(entries.map(\.id))
        for entry in entries {
            let imgURL = dir.appendingPathComponent("\(entry.id.uuidString).png")
            if !fm.fileExists(atPath: imgURL.path) {
                try? entry.image.write(to: imgURL, options: .atomic)
            }
        }
        // Clean up orphaned PNG files beyond the retention limit.
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "png" {
                let name = file.deletingPathExtension().lastPathComponent
                if let uuid = UUID(uuidString: name), !validIDs.contains(uuid) {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }

    private func loadFromDisk() {
        guard let dir = storageDirectory else { return }
        let indexURL = dir.appendingPathComponent("index.json")
        guard let data = try? Data(contentsOf: indexURL),
              let diskEntries = try? JSONDecoder().decode([DiskEntry].self, from: data) else { return }
        var loaded: [Entry] = []
        for item in diskEntries.prefix(Self.limit) {
            let imgURL = dir.appendingPathComponent("\(item.id.uuidString).png")
            guard let imgData = try? Data(contentsOf: imgURL) else { continue }
            let msgs = item.messages.map { ResultModel.Message(isUser: $0.isUser, text: $0.text) }
            loaded.append(Entry(id: item.id, date: item.date, messages: msgs, image: imgData,
                                providerRaw: item.providerRaw, model: item.model))
        }
        entries = loaded
    }
}

/// Finds the frontmost ordinary window under a point, for the double-tap capture.
enum WindowFinder {
    /// Returns the window's frame in global Cocoa coordinates.
    static func windowFrame(at cocoaPoint: CGPoint) -> CGRect? {
        let point = CGPoint(x: cocoaPoint.x, y: Geo.primaryHeight - cocoaPoint.y)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width >= 60, bounds.height >= 60, bounds.contains(point) else { continue }
            return CGRect(x: bounds.minX, y: Geo.primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        }
        return nil
    }
}
