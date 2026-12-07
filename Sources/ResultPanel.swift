import AppKit
import SwiftUI

final class ResultModel: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let isUser: Bool
        var text: String
    }

    @Published var messages: [Message] = []
    @Published var isLoading = true
    @Published var errorText: String?
    @Published var thumbnail: NSImage?
    @Published var maxBodyHeight: CGFloat = 420

    var onSend: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onHeight: ((CGFloat) -> Void)?

    var lastAnswer: String { messages.last(where: { !$0.isUser })?.text ?? "" }

    func appendToAnswer(_ delta: String) {
        if let last = messages.indices.last, !messages[last].isUser {
            messages[last].text += delta
        } else {
            messages.append(Message(isUser: false, text: delta))
        }
    }

    func ask(_ question: String) {
        messages.append(Message(isUser: true, text: question))
        errorText = nil
        isLoading = true
        onSend?(question)
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct BodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ResultView: View {
    @ObservedObject var model: ResultModel
    @State private var draft = ""
    @State private var bodyHeight: CGFloat = 0
    @State private var copied = false
    @FocusState private var followUpFocused: Bool

    static let cornerRadius: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                Divider().opacity(0.6)
                    .overlay(LoadingBar().opacity(model.isLoading ? 1 : 0).animation(.easeOut(duration: 0.3), value: model.isLoading))
                conversation
                Divider().opacity(0.6)
                followUp
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: HeightKey.self, value: proxy.size.height)
            })
            Spacer(minLength: 0)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .onPreferenceChange(HeightKey.self) { model.onHeight?($0) }
        .onAppear { followUpFocused = true }
    }

    private var header: some View {
        HStack(spacing: 9) {
            if let thumbnail = model.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 34, height: 26)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Claude").font(.system(size: 12.5, weight: .semibold))
                Text(ClaudeSession.modelLabel).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer()
            iconButton(copied ? "checkmark" : "doc.on.doc", help: "Copy answer") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.lastAnswer, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            }
            .disabled(model.lastAnswer.isEmpty)
            iconButton("xmark", help: "Close (Esc)") { model.onClose?() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.messages) { message in
                        if message.isUser {
                            Text(message.text)
                                .font(.system(size: 13))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.08)))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .id(message.id)
                        } else {
                            MarkdownView(text: message.text)
                                .id(message.id)
                                .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                    }
                    if model.isLoading, model.messages.last?.isUser ?? true {
                        HStack(spacing: 9) {
                            ThinkingDots()
                            Text("Looking…").font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                        .frame(height: 20)
                        .transition(.opacity)
                    }
                    if let error = model.errorText {
                        Label {
                            Text(error).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.22), value: model.messages.count)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: BodyHeightKey.self, value: proxy.size.height)
                })
            }
            .frame(height: min(max(bodyHeight, 44), model.maxBodyHeight))
            .onPreferenceChange(BodyHeightKey.self) { bodyHeight = $0 }
            .onChange(of: model.messages.count) {
                // Bring a new follow-up question to the top so its answer streams into view.
                if let last = model.messages.last, last.isUser {
                    withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(last.id, anchor: .top) }
                }
            }
        }
    }

    private var followUp: some View {
        HStack(spacing: 8) {
            TextField("Ask a follow-up…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($followUpFocused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 19))
            }
            .buttonStyle(.plain)
            .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
            .disabled(!canSend)
            .help("Send")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var canSend: Bool {
        !model.isLoading && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        model.ask(draft.trimmingCharacters(in: .whitespacesAndNewlines))
        draft = ""
    }
}

private let chromaticColors: [Color] = [
    Color(red: 0.27, green: 0.60, blue: 1.0), Color(red: 0.62, green: 0.44, blue: 1.0),
    Color(red: 1.0, green: 0.42, blue: 0.72), Color(red: 1.0, green: 0.68, blue: 0.36),
]

/// Three dots that light up in turn, in the same colours as the lasso.
private struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = max(0, sin(time * 5.5 - Double(index) * 0.9))
                    Circle()
                        .fill(chromaticColors[index])
                        .frame(width: 6, height: 6)
                        .scaleEffect(0.7 + 0.5 * wave)
                        .opacity(0.4 + 0.6 * wave)
                }
            }
        }
    }
}

/// A hairline of colour that runs under the header while an answer is on its way.
private struct LoadingBar: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            GeometryReader { proxy in
                Capsule()
                    .fill(LinearGradient(colors: [.clear] + chromaticColors + [.clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * 0.55)
                    .offset(x: proxy.size.width * (phase * 1.55 - 0.55))
            }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Borderless panel that can take keyboard focus without activating the app, so the
/// app the user was working in stays frontmost.
final class ResultPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class ResultPanelController: NSObject, NSWindowDelegate {
    let model = ResultModel()
    var onClose: (() -> Void)?

    private let panel: ResultPanel
    private let anchor: CGRect
    private let screen: NSScreen
    private let side: Side
    private var lastSetFrame: CGRect = .zero
    private var movedByUser = false
    private var closed = false

    private enum Side { case right, left, below, above }

    private static let width: CGFloat = 400
    private static let gap: CGFloat = 14
    private static let chromeHeight: CGFloat = 92   // header + follow-up field + dividers
    private static let maxHeight: CGFloat = 600

    var frame: CGRect { panel.frame }
    var contentView: NSView? { panel.contentView }

    init(selection: Selection) {
        anchor = selection.rect
        screen = selection.screen
        let visible = Self.usableFrame(of: selection.screen)

        // Prefer sitting beside the selection; fall back to below or above when it hugs both edges.
        if anchor.maxX + Self.gap + Self.width <= visible.maxX {
            side = .right
        } else if anchor.minX - Self.gap - Self.width >= visible.minX {
            side = .left
        } else if anchor.minY - visible.minY >= visible.maxY - anchor.maxY {
            side = .below
        } else {
            side = .above
        }

        panel = ResultPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 150),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        let room: CGFloat
        switch side {
        case .right, .left: room = visible.height
        case .below: room = anchor.minY - Self.gap - visible.minY
        case .above: room = visible.maxY - anchor.maxY - Self.gap
        }
        model.maxBodyHeight = max(120, min(Self.maxHeight, room) - Self.chromeHeight)
        model.onClose = { [weak self] in self?.close() }
        model.onHeight = { [weak self] height in self?.layout(height: height) }

        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: ResultView.cornerRadius)

        let host = NSHostingView(rootView: ResultView(model: model))
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
    }

    func show() {
        layout(height: 150)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)

        // Grow out of the selection: fade in while springing up from slightly smaller,
        // starting a few points closer to the frame it belongs to.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
        guard let layer = panel.contentView?.layer else { return }
        let scale: CGFloat = 0.9
        let size = panel.frame.size
        var offset = CGSize.zero
        switch side {
        case .right: offset.width = -18
        case .left: offset.width = 18
        case .below: offset.height = 18
        case .above: offset.height = -18
        }
        // The layer is anchored at its corner, so re-centre the scale by hand.
        var start = CATransform3DMakeTranslation(size.width * (1 - scale) / 2 + offset.width,
                                                 size.height * (1 - scale) / 2 + offset.height, 0)
        start = CATransform3DScale(start, scale, scale, 1)
        let pop = CASpringAnimation(keyPath: "transform")
        pop.fromValue = start
        pop.toValue = CATransform3DIdentity
        pop.mass = 1
        pop.stiffness = 300
        pop.damping = 22
        pop.duration = pop.settlingDuration
        layer.add(pop, forKey: "pop")
    }

    func close() {
        guard !closed else { return }
        closed = true
        let panel = panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
        onClose?()
    }

    func contains(_ point: CGPoint) -> Bool {
        panel.isVisible && panel.frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    func windowDidMove(_ notification: Notification) {
        if panel.frame.origin != lastSetFrame.origin { movedByUser = true }
    }

    private static func usableFrame(of screen: NSScreen) -> CGRect {
        screen.visibleFrame.insetBy(dx: 10, dy: 10)
    }

    /// Re-fits the panel whenever the SwiftUI content changes height, keeping it
    /// anchored to the selection and inside the visible screen.
    private func layout(height requested: CGFloat) {
        guard !closed, requested > 0 else { return }
        let visible = Self.usableFrame(of: screen)
        let height = min(requested.rounded(.up), visible.height)
        var frame = CGRect(x: 0, y: 0, width: Self.width, height: height)

        if movedByUser {
            // Respect where the user dragged it; grow downward from the same top edge.
            frame.origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - height)
        } else {
            switch side {
            case .right:
                frame.origin = CGPoint(x: anchor.maxX + Self.gap, y: anchor.maxY - height)
            case .left:
                frame.origin = CGPoint(x: anchor.minX - Self.gap - Self.width, y: anchor.maxY - height)
            case .below:
                frame.origin = CGPoint(x: anchor.midX - Self.width / 2, y: anchor.minY - Self.gap - height)
            case .above:
                frame.origin = CGPoint(x: anchor.midX - Self.width / 2, y: anchor.maxY + Self.gap)
            }
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - Self.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)
        }

        guard frame != panel.frame else { return }
        lastSetFrame = frame
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// Stretchable rounded-rect mask; gives the material true rounded corners and a matching shadow.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
