import AppKit
import Vision

/// On-device text recognition for the "Copy text" action. Nothing leaves the Mac.
enum TextRecognizer {
    /// Vision runs one recognition at a time anyway; a serial queue keeps a request
    /// made during the warm-up waiting in line instead of tying up a second thread.
    private static let queue = DispatchQueue(label: "local.circletosearch.ocr", qos: .userInitiated)

    static func recognize(_ image: CGImage, completion: @escaping (String) -> Void) {
        queue.async {
            let text = read(image)
            DispatchQueue.main.async { completion(text) }
        }
    }

    /// The first recognition in a newly built copy of the app takes close to a minute,
    /// because the system compiles the text model for it; later ones take a fraction of
    /// a second. Paying that cost at launch keeps "Copy text" quick when it is used.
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

/// Recent questions, so an answer can be brought back after its popover is closed.
/// Kept in memory only: quitting the app forgets everything, screenshots included.
final class HistoryStore {
    struct Entry {
        let id: UUID
        var date: Date
        var messages: [ResultModel.Message]
        let image: Data

        /// First line of the first answer, for the menu.
        var title: String {
            let answer = messages.first(where: { !$0.isUser })?.text ?? ""
            let line = answer.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled"
            let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            return plain.count > 48 ? String(plain.prefix(47)) + "…" : plain
        }
    }

    static let shared = HistoryStore()
    private static let limit = 12

    private(set) var entries: [Entry] = []

    /// Adds a conversation, or updates it if it was reopened from history.
    func save(id: UUID, messages: [ResultModel.Message], image: Data) {
        guard messages.contains(where: { !$0.isUser && !$0.text.isEmpty }) else { return }
        entries.removeAll { $0.id == id }
        entries.insert(Entry(id: id, date: Date(), messages: messages, image: image), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    func clear() {
        entries.removeAll()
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

        // The list is ordered front to back, so the first hit is the one the user sees.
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
