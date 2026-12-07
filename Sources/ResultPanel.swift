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
    @Published var maxBodyHeight: CGFloat = 420
    /// What Claude is doing right now, when it is not writing ("Searching the web…").
    @Published var statusText: String?
    /// Pinned popovers stay open when the user clicks elsewhere.
    @Published var isPinned = false
    /// Short-lived label for the "Copy text" chip ("Copied", "No text found").
    @Published var copyTextFeedback: String?

    /// Receives the prompt to send to Claude.
    var onSend: ((String) -> Void)?
    var onCopyText: (() -> Void)?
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

    /// `label` is what appears in the conversation; `prompt` is what Claude receives.
    func ask(_ label: String, prompt: String? = nil) {
        messages.append(Message(isUser: true, text: label))
        errorText = nil
        isLoading = true
        // The built-in prompts are written in English; say which language the answer should be in.
        onSend?(prompt.map { "\($0) Answer in \(AppSettings.shared.replyLanguageName)." } ?? label)
    }

    static let readingText = "Reading…"

    static func copyTextIcon(for feedback: String?) -> String {
        switch feedback {
        case nil: return "text.viewfinder"
        case readingText: return "hourglass"
        default: return "checkmark"
        }
    }

    func flashCopyTextFeedback(_ text: String) {
        copyTextFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.copyTextFeedback == text { self?.copyTextFeedback = nil }
        }
    }
}

// MARK: - Palette

private extension Color {
    /// Claude's terracotta.
    static let claude = Color(red: 0.851, green: 0.467, blue: 0.341)
}

private let chromaticColors: [Color] = [
    Color(red: 0.27, green: 0.60, blue: 1.0), Color(red: 0.62, green: 0.44, blue: 1.0),
    Color(red: 1.0, green: 0.42, blue: 0.72), Color(red: 1.0, green: 0.68, blue: 0.36),
]

/// The Claude mark for the header. It is read from the Claude app installed on this
/// Mac rather than bundled, so the logo itself never ships with this project. Without
/// the app, a plain spark on Claude's colour stands in.
private enum ClaudeLogo {
    static let appIcon: NSImage? = {
        let identifiers = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]
        guard let url = identifiers.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }()
}

private struct ClaudeMark: View {
    var size: CGFloat = 28

    var body: some View {
        if let icon = ClaudeLogo.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color.claude)
                .frame(width: size * 0.84, height: size * 0.84)
                .overlay(Image(systemName: "sparkle").font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white))
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Popover content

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

    static let cornerRadius: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                LoadingBar()
                    .opacity(model.isLoading ? 1 : 0)
                    .animation(.easeOut(duration: 0.3), value: model.isLoading)
                conversation
                if !model.isLoading, !model.messages.isEmpty {
                    quickActions.transition(.opacity)
                }
                followUp
            }
            .animation(.easeOut(duration: 0.18), value: model.isLoading)
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: HeightKey.self, value: proxy.size.height)
            })
            Spacer(minLength: 0)
        }
        .overlay(
            // A lit top edge that fades down the sides, like the rim of a pane of glass.
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.42), Color.primary.opacity(0.10)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .onPreferenceChange(HeightKey.self) { model.onHeight?($0) }
        .onAppear { followUpFocused = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ClaudeMark()
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude").font(.system(size: 13.5, weight: .semibold))
                Text(AppSettings.shared.modelLabel).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.isPinned.toggle() } label: {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(HeaderButtonStyle(tint: model.isPinned ? .claude : nil))
            .help(model.isPinned ? "Unpin: close when clicking elsewhere" : "Pin: keep open when clicking elsewhere")

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.lastAnswer, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(HeaderButtonStyle(tint: copied ? .green : nil))
            .disabled(model.lastAnswer.isEmpty)
            .help("Copy answer")

            Button { model.onClose?() } label: { Image(systemName: "xmark") }
                .buttonStyle(HeaderButtonStyle())
                .help("Close (Esc)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 12)
        .padding(.bottom, 9)
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(model.messages) { message in
                        if message.isUser {
                            Text(message.text)
                                .font(.system(size: 13))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(
                                    UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 13,
                                                           bottomTrailingRadius: 4, topTrailingRadius: 13, style: .continuous)
                                        .fill(Color.claude.opacity(0.16))
                                )
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 40)
                                .id(message.id)
                        } else {
                            MarkdownView(text: message.text)
                                .id(message.id)
                                .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                    }
                    if model.isLoading, model.statusText != nil || (model.messages.last?.isUser ?? true) {
                        HStack(spacing: 9) {
                            ThinkingDots()
                            Text(model.statusText ?? "Looking…").font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                        .frame(height: 22)
                        .transition(.opacity)
                    }
                    if let error = model.errorText {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(error).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.10)))
                    }
                }
                .animation(.easeOut(duration: 0.22), value: model.messages.count)
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: BodyHeightKey.self, value: proxy.size.height)
                })
            }
            .scrollIndicators(.never)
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

    /// One-click follow-ups, so the common questions never have to be typed.
    private var quickActions: some View {
        let language = AppSettings.shared.replyLanguageName
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Translate", "character.bubble") {
                    model.ask("Translate", prompt: "Translate the text in the image into \(language). Give only the translation.")
                }
                chip("Explain", "lightbulb") {
                    model.ask("Explain", prompt: "Explain what this is and what it means, in a few short sentences.")
                }
                chip("Summarize", "text.alignleft") {
                    model.ask("Summarize", prompt: "Summarize the content of the image in a few short bullet points.")
                }
                chip(model.copyTextFeedback ?? "Copy text", ResultModel.copyTextIcon(for: model.copyTextFeedback)) {
                    model.onCopyText?()
                }
                chip("Search web", "globe") {
                    model.ask("Search web", prompt: "Search the web for what is shown in the image and tell me the most "
                        + "useful current facts about it, briefly, with the sources as links.")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 30)
        }
        // The row scrolls sideways; fading the trailing edge shows there is more.
        .mask(HStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 34)
        })
        .padding(.bottom, 9)
    }

    private func chip(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
        }
        .buttonStyle(ChipButtonStyle())
    }

    private var followUp: some View {
        HStack(spacing: 8) {
            TextField("Ask a follow-up…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($followUpFocused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(canSend ? Color.claude : Color.primary.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .animation(.easeOut(duration: 0.15), value: canSend)
            .help("Send")
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(followUpFocused ? 0.07 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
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

private struct ChipButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(0.78))
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.11 : 0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Round icon button that lights up under the pointer.
private struct HeaderButtonStyle: ButtonStyle {
    var tint: Color?
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(tint ?? Color.primary.opacity(isEnabled ? 0.62 : 0.25))
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.11 : 0.06)))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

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

// MARK: - Panel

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
    private var settingFrame = false
    private var movedByUser = false
    private var closed = false

    private enum Side { case right, left, below, above }

    private static let width: CGFloat = 420
    private static let gap: CGFloat = 14
    private static let chromeHeight: CGFloat = 148   // header + quick actions + follow-up field
    private static let maxHeight: CGFloat = 600

    /// Transparent border around the glass so its soft shadow has room to fall
    /// instead of being cut off at the window's edge.
    private let margin: CGFloat

    /// The visible panel, without the transparent border.
    var frame: CGRect { panel.frame.insetBy(dx: margin, dy: margin) }
    var isKey: Bool { panel.isKeyWindow }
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
        if #available(macOS 26.0, *) { margin = 44 } else { margin = 0 }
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

        let host = NSHostingView(rootView: ResultView(model: model))
        // The panel is sized by `layout(height:)` alone. Left to its defaults the hosting
        // view also resizes the window to fit its content, growing it downward and
        // straight off the bottom of the screen.
        host.sizingOptions = []
        let background = Self.makeBackground(for: host)
        let container = NSView(frame: panel.contentLayoutRect)
        container.wantsLayer = true
        background.frame = container.bounds.insetBy(dx: margin, dy: margin)
        background.autoresizingMask = [.width, .height]
        container.addSubview(background)
        panel.contentView = container
        // Glass casts its own shadow; the window's would be a plain rectangle.
        if margin > 0 { panel.hasShadow = false }
    }

    /// Liquid Glass where the system has it, the popover material everywhere else.
    private static func makeBackground(for content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = ResultView.cornerRadius
            // A wash of the window colour keeps text readable over busy or dark content.
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.62)
            glass.contentView = content
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = roundedMask(radius: ResultView.cornerRadius)
        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)
        return effect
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

        // The window shadow is traced from whatever is on screen at that instant, so it
        // has to be redrawn once the panel has stopped moving.
        let panel = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + pop.duration + 0.05) { panel.invalidateShadow() }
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
        panel.isVisible && frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    /// Only a real drag counts as the user placing the panel: the mouse button is
    /// down and the move did not come from `layout(height:)`.
    func windowDidMove(_ notification: Notification) {
        if !settingFrame, NSEvent.pressedMouseButtons & 1 != 0 { movedByUser = true }
    }

    private static func usableFrame(of screen: NSScreen) -> CGRect {
        screen.visibleFrame.insetBy(dx: 10, dy: 10)
    }

    /// Re-fits the panel whenever the SwiftUI content changes height, keeping it
    /// anchored to the selection and always inside the visible screen.
    private func layout(height requested: CGFloat) {
        guard !closed, requested > 0 else { return }
        // If the user dragged the panel to another display, keep it on that one.
        let visible = Self.usableFrame(of: movedByUser ? (panel.screen ?? screen) : screen)
        let height = min(requested.rounded(.up), visible.height)
        var frame = CGRect(x: 0, y: 0, width: Self.width, height: height)

        if movedByUser {
            // Respect where the user dragged it; grow downward from the same top edge.
            frame.origin = CGPoint(x: self.frame.minX, y: self.frame.maxY - height)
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
        }
        // Whatever the case, never let it leave the screen: slide it back in instead.
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - Self.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)

        let windowFrame = frame.insetBy(dx: -margin, dy: -margin)
        guard windowFrame != panel.frame else { return }
        settingFrame = true
        panel.setFrame(windowFrame, display: true)
        settingFrame = false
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
