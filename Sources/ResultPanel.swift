import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ResultModel: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let isUser: Bool
        var text: String
    }

    @Published var messages: [Message] = []
    @Published var isLoading = false
    @Published var isCapturing = false
    @Published var errorText: String?
    @Published var statusText: String?
    @Published var isPinned = false
    @Published var isWide = false
    @Published var copyTextFeedback: String?
    @Published var isReadingText = false
    @Published var imageFeedback: String?
    @Published var previewImage: NSImage?
    @Published var previewPixelSize: CGSize = .zero
    @Published var imageExpanded = false

    // Per-query selected provider/model/effort (defaults to AppSettings.shared, editable right in the popover).
    @Published var selectedProvider: AIProvider = AppSettings.shared.provider
    @Published var selectedModel: String = AppSettings.shared.model
    @Published var selectedEffort: String = AppSettings.shared.effort

    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?
    var onCopyText: (() -> Void)?
    var onCopyImage: (() -> Void)?
    var onSaveImage: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onClose: (() -> Void)?
    var onIdealHeight: ((CGFloat) -> Void)?
    var onWidthToggle: ((Bool) -> Void)?

    private(set) var lastPromptSent: String?
    private(set) var lastUserQuestion: String = ""

    var lastAnswer: String { messages.last(where: { !$0.isUser })?.text ?? "" }
    var hasConversation: Bool { !messages.isEmpty || isLoading || errorText != nil }

    var activeModelShortName: String {
        selectedProvider.modelDisplayName(for: selectedModel)
    }

    func selectProvider(_ provider: AIProvider) {
        selectedProvider = provider
        AppSettings.shared.provider = provider
        selectedModel = AppSettings.shared.model
    }

    func selectProviderAndModel(_ provider: AIProvider, modelID: String) {
        selectedProvider = provider
        AppSettings.shared.provider = provider
        selectedModel = modelID
        AppSettings.shared.model = modelID
    }

    func selectModel(_ modelID: String) {
        selectedModel = modelID
        AppSettings.shared.model = modelID
    }

    func selectEffort(_ effort: String) {
        selectedEffort = effort
        AppSettings.shared.effort = effort
    }

    func appendToAnswer(_ delta: String) {
        if let last = messages.indices.last, !messages[last].isUser {
            messages[last].text += delta
        } else {
            messages.append(Message(isUser: false, text: delta))
        }
    }

    func ask(_ label: String?, prompt: String? = nil) {
        if let label, !label.isEmpty {
            messages.append(Message(isUser: true, text: label))
            lastUserQuestion = label
        }
        errorText = nil
        isLoading = true
        let resolvedPrompt: String
        if let prompt {
            resolvedPrompt = "\(prompt) Answer in \(AppSettings.shared.replyLanguageName)."
        } else if let label, !label.isEmpty {
            resolvedPrompt = label
        } else {
            resolvedPrompt = AIPrompts.firstPrompt
        }
        lastPromptSent = resolvedPrompt
        onSend?(resolvedPrompt)
    }

    static var readingText: String { L10n.t("Reading…", cs: "Čtu text…") }

    static func copyTextIcon(for feedback: String?, isReading: Bool = false) -> String {
        if isReading { return "hourglass" }
        switch feedback {
        case nil: return "text.viewfinder"
        case "Reading…", "Čtu text…": return "hourglass"
        default: return "checkmark"
        }
    }

    func flashCopyTextFeedback(_ text: String) {
        isReadingText = false
        copyTextFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.copyTextFeedback == text { self?.copyTextFeedback = nil }
        }
    }

    func flashImageFeedback(_ text: String) {
        imageFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.imageFeedback == text { self?.imageFeedback = nil }
        }
    }
}

// MARK: - Native Menu Anchor (preserves 100% custom SwiftUI pill styling on macOS)

private final class MenuActionProxy: NSObject {
    var handlers: [() -> Void] = []
    @objc func invoke(_ sender: NSMenuItem) {
        let index = sender.tag
        guard index >= 0, index < handlers.count else { return }
        handlers[index]()
    }
}

private final class AnchorBox: ObservableObject {
    weak var view: NSView?
    let proxy = MenuActionProxy()

    func showMenu(_ build: (NSMenu, (String, String?, Bool, @escaping () -> Void) -> NSMenuItem) -> Void) {
        guard let view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        proxy.handlers.removeAll()
        let makeItem: (String, String?, Bool, @escaping () -> Void) -> NSMenuItem = { [weak self] title, symbol, checked, action in
            let item = NSMenuItem(title: title, action: #selector(MenuActionProxy.invoke(_:)), keyEquivalent: "")
            item.target = self?.proxy
            let idx = self?.proxy.handlers.count ?? 0
            self?.proxy.handlers.append(action)
            item.tag = idx
            item.state = checked ? .on : .off
            if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
                img.isTemplate = true
                item.image = img
            }
            return item
        }
        build(menu, makeItem)
        ResultPanel.beginExplicitMenuTracking()
        defer { ResultPanel.endExplicitMenuTracking() }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: view)
    }
}

private struct MenuAnchorView: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        box.view = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private struct SelectorPillButton<Content: View>: View {
    let helpText: String
    let buildMenu: (NSMenu, (String, String?, Bool, @escaping () -> Void) -> NSMenuItem) -> Void
    @ViewBuilder let content: () -> Content

    @StateObject private var anchor = AnchorBox()
    @State private var hovering = false

    var body: some View {
        Button {
            anchor.showMenu(buildMenu)
        } label: {
            HStack(spacing: 5) {
                content()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(hovering ? .secondary : .tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(hovering ? 0.11 : 0.055))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(hovering ? 0.15 : 0.08), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
        .background(MenuAnchorView(box: anchor))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: hovering)
        .help(helpText)
    }
}

private struct TactileScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.95
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.76), value: configuration.isPressed)
    }
}

// MARK: - Palette & Brand Marks

let chromaticColors: [Color] = [
    Color(red: 0.27, green: 0.60, blue: 1.0), Color(red: 0.62, green: 0.44, blue: 1.0),
    Color(red: 1.0, green: 0.42, blue: 0.72), Color(red: 1.0, green: 0.68, blue: 0.36),
]

private enum ClaudeLogo {
    static let appIcon: NSImage? = {
        let identifiers = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]
        guard let url = identifiers.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }()
}

private struct ProviderMark: View {
    let provider: AIProvider
    var size: CGFloat = 24

    var body: some View {
        if (provider == .claudeCLI || provider == .anthropicAPI), let icon = ClaudeLogo.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(provider.accentColor)
                .frame(width: size * 0.86, height: size * 0.86)
                .overlay(
                    Image(systemName: provider.symbolName)
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                )
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Popover content

private struct BodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ResultView: View {
    @ObservedObject var model: ResultModel
    @ObservedObject var settings = AppSettings.shared
    @State private var draft = ""
    @State private var bodyHeight: CGFloat = 64
    @State private var copied = false
    @State private var stripHovering = false
    @State private var sendHovering = false
    @FocusState private var followUpFocused: Bool

    static let cornerRadius: CGFloat = 22

    private var showQuickActions: Bool { !model.isLoading && !model.isCapturing }
    private var showLargePreview: Bool { !model.hasConversation || model.imageExpanded }

    var body: some View {
        // Flexible top-to-bottom layout: header is ALWAYS pinned at top, composer ALWAYS pinned
        // at bottom, and middle content (preview or scrollable conversation) smoothly fills any size.
        VStack(spacing: 0) {
            header
            ZStack(alignment: .center) {
                Rectangle()
                    .fill(Color.primary.opacity(0.075))
                    .frame(height: 0.75)
                LoadingBar(accent: model.selectedProvider.accentColor)
                    .opacity(model.isLoading || model.isCapturing ? 1 : 0)
                    .animation(.easeInOut(duration: 0.28), value: model.isLoading || model.isCapturing)
            }
            .frame(height: 2)

            if model.hasConversation {
                if model.previewImage != nil {
                    screenshotPreview
                }
                conversation
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                if model.previewImage != nil {
                    screenshotPreview
                } else {
                    HStack(spacing: 10) {
                        ThinkingDots()
                        Text(L10n.t("Capturing selection…", cs: "Snímám výběr…"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
            }

            if showQuickActions {
                quickActions
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }

            composerCard
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: showLargePreview)
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: showQuickActions)
        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: model.hasConversation)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            // Pure Apple Liquid Glass optical specular rim (clean, no cheap RGB glow).
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.32), Color.white.opacity(0.10), Color.white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
        )
        .overlay(alignment: .bottomTrailing) {
            ResizeGripIndicator()
                .padding(.trailing, 5)
                .padding(.bottom, 5)
                .allowsHitTesting(false)
        }
        .background(keyboardShortcuts)
        .onAppear {
            followUpFocused = true
            notifyIdealHeight()
        }
        .onChange(of: model.hasConversation) { notifyIdealHeight() }
        .onChange(of: model.isLoading) { notifyIdealHeight() }
        .onChange(of: model.isCapturing) { notifyIdealHeight() }
        .onChange(of: model.imageExpanded) { notifyIdealHeight() }
        .onChange(of: model.previewImage != nil) { notifyIdealHeight() }
        .onChange(of: bodyHeight) { notifyIdealHeight() }
    }

    /// Computes a generous desired height for auto-sizing before the user manually resizes.
    /// Deferred asynchronously so it never triggers SwiftUI layout re-entrancy or clipping.
    private func notifyIdealHeight() {
        let headerH: CGFloat = 46
        let quickH: CGFloat = showQuickActions ? 40 : 0
        let composerH: CGFloat = 94

        let middleH: CGFloat
        if !model.hasConversation {
            if let img = model.previewImage {
                let aspect = img.size.height / max(img.size.width, 1)
                let estWidth: CGFloat = 512
                let naturalH = min(max(estWidth * aspect, 136), 252)
                middleH = naturalH + 22
            } else {
                middleH = 92
            }
        } else {
            let previewStripH: CGFloat = model.previewImage == nil ? 0 : (model.imageExpanded ? 310 : 46)
            let convoH = max(bodyHeight + 14, 92)
            middleH = previewStripH + convoH
        }

        let desired = headerH + middleH + quickH + composerH
        DispatchQueue.main.async {
            model.onIdealHeight?(desired)
        }
    }

    // MARK: Keyboard shortcuts

    private var keyboardShortcuts: some View {
        Group {
            Button("") { model.isPinned.toggle() }.keyboardShortcut("p", modifiers: .command)
            Button("") { model.onCopyText?() }.keyboardShortcut("c", modifiers: [.command, .shift])
            Button("") { model.onCopyImage?() }.keyboardShortcut("i", modifiers: [.command, .shift])
            ForEach(Array(settings.quickActions.prefix(5).enumerated()), id: \.element.id) { idx, action in
                Button("") {
                    if !model.isLoading && !model.isCapturing {
                        let label = L10n.quickActionTitle(action.title)
                        model.ask(label, prompt: settings.expandedPrompt(action.prompt))
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }

    // MARK: Clean Minimal Header

    private var header: some View {
        HStack(spacing: 8) {
            ProviderMark(provider: model.selectedProvider, size: 21)

            Text(model.selectedProvider.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.92))

            if model.previewPixelSize.width > 0 {
                Text(String(format: "%d × %d", Int(model.previewPixelSize.width), Int(model.previewPixelSize.height)))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 2)
            }

            Spacer(minLength: 6)

            HStack(spacing: 3) {
                if !model.lastAnswer.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.lastAnswer, forType: .string)
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                            withAnimation(.easeOut(duration: 0.2)) { copied = false }
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "square.on.square")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(HeaderButtonStyle(tint: copied ? .green : nil, activeFill: copied))
                    .help(L10n.t("Copy answer", cs: "Kopírovat odpověď"))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }

                Button {
                    model.isWide.toggle()
                    model.onWidthToggle?(model.isWide)
                } label: {
                    Image(systemName: model.isWide ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.line.vertical.and.arrow.right")
                }
                .buttonStyle(HeaderButtonStyle(activeFill: model.isWide))
                .help(model.isWide ? L10n.t("Compact width", cs: "Kompaktní šířka") : L10n.t("Wider view", cs: "Širší pohled"))

                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { model.isPinned.toggle() }
                } label: {
                    Image(systemName: model.isPinned ? "pin.fill" : "pin")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(HeaderButtonStyle(tint: model.isPinned ? model.selectedProvider.accentColor : nil, activeFill: model.isPinned))
                .help(model.isPinned ? L10n.t("Unpin (⌘P)", cs: "Odepnout (⌘P)") : L10n.t("Pin: keep open when clicking elsewhere (⌘P)", cs: "Připnout: nechat otevřené při kliknutí mimo (⌘P)"))

                Button { model.onClose?() } label: { Image(systemName: "xmark") }
                    .buttonStyle(HeaderButtonStyle(subtleResting: true))
                    .help(L10n.t("Close (Esc)", cs: "Zavřít (Esc)"))
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: model.lastAnswer.isEmpty)
        }
        .padding(.leading, 14)
        .padding(.trailing, 11)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    // MARK: Screenshot Preview Card

    @ViewBuilder
    private var screenshotPreview: some View {
        if let image = model.previewImage {
            VStack(spacing: 0) {
                if showLargePreview {
                    ZStack(alignment: .bottomTrailing) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: model.imageExpanded ? 310 : 244)
                                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 2)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.85)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .onTapGesture {
                            if model.hasConversation {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    model.imageExpanded.toggle()
                                }
                            }
                        }

                        HStack(spacing: 5) {
                            if let feedback = model.imageFeedback {
                                Text(feedback)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.green.opacity(0.86)))
                                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                            }
                            PreviewOverlayPill(symbol: "photo.on.rectangle", label: L10n.t("Copy", cs: "Kopírovat"), help: L10n.t("Copy image (⌘⇧I)", cs: "Kopírovat obrázek (⌘⇧I)")) {
                                model.onCopyImage?()
                            }
                            PreviewOverlayPill(symbol: "square.and.arrow.down", label: nil, help: L10n.t("Save image as PNG…", cs: "Uložit obrázek jako PNG…")) {
                                model.onSaveImage?()
                            }
                            if model.hasConversation {
                                PreviewOverlayPill(symbol: "chevron.up", label: nil, help: L10n.t("Collapse preview", cs: "Sbalit náhled")) {
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                        model.imageExpanded = false
                                    }
                                }
                            }
                        }
                        .animation(.spring(response: 0.25, dampingFraction: 0.82), value: model.imageFeedback)
                        .padding(8)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                } else {
                    HStack(spacing: 9) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 38, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
                            )

                        VStack(alignment: .leading, spacing: 0.5) {
                            Text(L10n.t("Captured region", cs: "Zachycená oblast"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.84))
                            Text(L10n.t("Click to inspect", cs: "Klikni pro zvětšení"))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }

                        Spacer(minLength: 6)

                        if let feedback = model.imageFeedback {
                            Text(feedback)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .transition(.opacity)
                        }

                        HStack(spacing: 2) {
                            Button { model.onCopyImage?() } label: {
                                Image(systemName: "photo.on.rectangle")
                            }
                            .buttonStyle(StripIconButtonStyle())
                            .help(L10n.t("Copy image (⌘⇧I)", cs: "Kopírovat obrázek (⌘⇧I)"))

                            Button { model.onSaveImage?() } label: {
                                Image(systemName: "square.and.arrow.down")
                            }
                            .buttonStyle(StripIconButtonStyle())
                            .help(L10n.t("Save image…", cs: "Uložit obrázek…"))

                            Button {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    model.imageExpanded = true
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(StripIconButtonStyle())
                            .help(L10n.t("Expand preview", cs: "Rozbalit náhled"))
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 6)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.primary.opacity(stripHovering ? 0.075 : 0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.primary.opacity(stripHovering ? 0.13 : 0.075), lineWidth: 0.75)
                    )
                    .onHover { stripHovering = $0 }
                    .animation(.easeOut(duration: 0.16), value: stripHovering)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            model.imageExpanded = true
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                }
            }
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.messages) { message in
                        if message.isUser {
                            Text(message.text)
                                .font(.system(size: 13.5))
                                .lineSpacing(2)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8.5)
                                .background(
                                    UnevenRoundedRectangle(
                                        topLeadingRadius: 15, bottomLeadingRadius: 15,
                                        bottomTrailingRadius: 5, topTrailingRadius: 15,
                                        style: .continuous
                                    )
                                    .fill(model.selectedProvider.accentColor.opacity(0.15))
                                )
                                .overlay(
                                    UnevenRoundedRectangle(
                                        topLeadingRadius: 15, bottomLeadingRadius: 15,
                                        bottomTrailingRadius: 5, topTrailingRadius: 15,
                                        style: .continuous
                                    )
                                    .strokeBorder(model.selectedProvider.accentColor.opacity(0.24), lineWidth: 0.75)
                                )
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 52)
                                .id(message.id)
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .offset(y: 6)),
                                    removal: .opacity
                                ))
                        } else {
                            MarkdownView(text: message.text)
                                .id(message.id)
                                .transition(.opacity)
                        }
                    }

                    if model.isLoading, model.statusText != nil || (model.messages.last?.isUser ?? true) {
                        HStack(spacing: 9) {
                            ThinkingDots()
                            Text(model.statusText ?? L10n.t("Thinking…", cs: "Přemýšlím…"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(height: 24)
                        .id("loading-indicator")
                        .transition(.opacity)
                    }

                    if let error = model.errorText {
                        errorCard(error)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("conversation-bottom")
                }
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: BodyHeightKey.self, value: proxy.size.height)
                })
            }
            .scrollIndicators(.automatic)
            .onPreferenceChange(BodyHeightKey.self) { newHeight in
                if abs(newHeight - bodyHeight) > 1 {
                    bodyHeight = newHeight
                }
            }
            .onChange(of: model.messages.count) {
                withAnimation(.easeOut(duration: 0.22)) {
                    scroll.scrollTo("conversation-bottom", anchor: .bottom)
                }
            }
            .onChange(of: model.lastAnswer.count) {
                if model.isLoading {
                    scroll.scrollTo("conversation-bottom", anchor: .bottom)
                }
            }
        }
    }

    private func errorCard(_ error: String) -> some View {
        let lower = error.lowercased()
        let isSetupError = lower.contains("api key") || lower.contains("cli") || lower.contains("settings")
            || lower.contains("klíč") || lower.contains("nastavení") || lower.contains("not found") || lower.contains("nenalezen")
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
                Text(error)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(.primary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                if isSetupError {
                    Button {
                        model.onOpenSettings?()
                    } label: {
                        Label(L10n.t("Settings…", cs: "Nastavení…"), systemImage: "gearshape")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                if model.previewImage != nil {
                    Button {
                        model.onRetry?()
                    } label: {
                        Label(L10n.t("Retry", cs: "Zkusit znovu"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(ChipButtonStyle())
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.26), lineWidth: 0.85)
        )
    }

    // MARK: Quick Actions

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(settings.quickActions.enumerated()), id: \.element.id) { idx, action in
                    let label = L10n.quickActionTitle(action.title)
                    let shortcutHint = idx < 5 ? " (⌘\(idx + 1))" : ""
                    chip(label, action.symbol, help: "\(label)\(shortcutHint)") {
                        model.ask(label, prompt: settings.expandedPrompt(action.prompt))
                    }
                }
                chip(model.copyTextFeedback ?? L10n.t("Copy text", cs: "Kopírovat text"), ResultModel.copyTextIcon(for: model.copyTextFeedback, isReading: model.isReadingText), help: L10n.t("Extract & copy text (⌘⇧C)", cs: "Vyčíst a zkopírovat text (⌘⇧C)")) {
                    model.onCopyText?()
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 24)
        }
        .mask(HStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 22)
        })
        .padding(.bottom, 9)
    }

    private func chip(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
        }
        .buttonStyle(ChipButtonStyle())
        .help(help)
    }

    // MARK: Mobbin-Style Two-Row Composer Card

    private var composerCard: some View {
        let placeholder = model.hasConversation
            ? L10n.t("Ask a follow-up…", cs: "Zeptej se dál…")
            : L10n.t("Ask anything about this… (⏎ for quick answer)", cs: "Zeptej se na cokoliv… (⏎ pro rychlou odpověď)")

        return VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($followUpFocused)
                .onSubmit(send)
                .onKeyPress(.upArrow) {
                    if draft.isEmpty, !model.lastUserQuestion.isEmpty {
                        draft = model.lastUserQuestion
                        return .handled
                    }
                    return .ignored
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

            HStack(spacing: 6) {
                modelSelectorPill

                if model.selectedProvider.supportsEffort {
                    effortSelectorPill
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                Spacer(minLength: 6)

                if !model.hasConversation && !model.isLoading && !model.isCapturing && draft.isEmpty {
                    Text("⏎")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                        .transition(.opacity)
                }

                ZStack {
                    if model.isLoading {
                        Button {
                            model.onStop?()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 27, height: 27)
                                .background(
                                    Circle()
                                        .fill(Color.red.opacity(0.88))
                                        .shadow(color: Color.red.opacity(0.28), radius: 5, y: 1)
                                )
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                        .help(L10n.t("Stop generating (Esc)", cs: "Zastavit generování (Esc)"))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                    } else {
                        Button(action: send) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(canSend ? Color(nsColor: .windowBackgroundColor) : .secondary)
                                .frame(width: 27, height: 27)
                                .background(
                                    Circle()
                                        .fill(canSend ? Color.primary.opacity(sendHovering ? 1.0 : 0.90) : Color.primary.opacity(0.10))
                                )
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                        .disabled(!canSend)
                        .onHover { sendHovering = $0 }
                        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: canSend)
                        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: sendHovering)
                        .help(model.hasConversation ? L10n.t("Send (⏎)", cs: "Odeslat (⏎)") : L10n.t("Send to \(model.activeModelShortName) (⏎)", cs: "Odeslat do \(model.activeModelShortName) (⏎)"))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.26, dampingFraction: 0.80), value: model.isLoading)
            }
            .animation(.spring(response: 0.26, dampingFraction: 0.84), value: model.selectedProvider.supportsEffort)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.primary.opacity(followUpFocused ? 0.065 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(followUpFocused ? 0.22 : 0.095),
                    lineWidth: 0.85
                )
        )
        .animation(.easeOut(duration: 0.20), value: followUpFocused)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private var modelSelectorPill: some View {
        SelectorPillButton(helpText: L10n.t("Choose AI provider & model", cs: "Vybrat AI providera a model"), buildMenu: buildModelMenu) {
            Circle()
                .fill(model.selectedProvider.accentColor)
                .frame(width: 7, height: 7)
            Text(model.activeModelShortName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
        }
    }

    private var effortSelectorPill: some View {
        SelectorPillButton(helpText: L10n.t("Choose reasoning effort", cs: "Vybrat úroveň přemýšlení"), buildMenu: buildEffortMenu) {
            Image(systemName: effortSymbol(for: model.selectedEffort))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(L10n.effortLabel(model.selectedEffort))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func effortSymbol(for level: String) -> String {
        switch level {
        case "low": return "hare"
        case "high": return "brain"
        default: return "gauge.with.dots.needle.50percent"
        }
    }

    private func buildModelMenu(_ menu: NSMenu, _ item: (String, String?, Bool, @escaping () -> Void) -> NSMenuItem) {
        let header = NSMenuItem(title: model.selectedProvider.displayName, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for choice in model.selectedProvider.presetModels {
            let checked = (choice.id == model.selectedModel)
            menu.addItem(item(choice.name, nil, checked) {
                model.selectModel(choice.id)
            })
        }
        if !model.selectedProvider.presetModels.contains(where: { $0.id == model.selectedModel }) {
            menu.addItem(item("\(model.selectedModel) (\(L10n.t("custom", cs: "vlastní")))", nil, true) {})
        }

        menu.addItem(.separator())
        let provHeader = NSMenuItem(title: L10n.t("Switch Provider", cs: "Přepnout providera"), action: nil, keyEquivalent: "")
        provHeader.isEnabled = false
        menu.addItem(provHeader)

        for provider in AIProvider.allCases {
            if provider == model.selectedProvider { continue }
            let subItem = NSMenuItem(title: provider.displayName, action: nil, keyEquivalent: "")
            if let img = NSImage(systemSymbolName: provider.symbolName, accessibilityDescription: provider.displayName) {
                img.isTemplate = true
                subItem.image = img
            }
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for choice in provider.presetModels {
                submenu.addItem(item(choice.name, nil, false) {
                    model.selectProviderAndModel(provider, modelID: choice.id)
                })
            }
            subItem.submenu = submenu
            menu.addItem(subItem)
        }

        menu.addItem(.separator())
        menu.addItem(item(L10n.t("Provider Settings…", cs: "Nastavení providerů…"), "gearshape", false) {
            model.onOpenSettings?()
        })
    }

    private func buildEffortMenu(_ menu: NSMenu, _ item: (String, String?, Bool, @escaping () -> Void) -> NSMenuItem) {
        let header = NSMenuItem(title: L10n.t("Reasoning Effort", cs: "Úroveň přemýšlení"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let levels: [(String, String)] = [
            ("low", "hare"),
            ("medium", "gauge.with.dots.needle.50percent"),
            ("high", "brain"),
        ]
        for (level, symbol) in levels {
            menu.addItem(item(L10n.effortMenuTitle(level), symbol, model.selectedEffort == level) {
                model.selectEffort(level)
            })
        }
    }

    private var canSend: Bool {
        if model.isLoading || model.isCapturing { return false }
        if !model.hasConversation { return true }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            model.ask(nil)
        } else {
            model.ask(trimmed)
        }
        draft = ""
    }
}

/// Subtle frosted glass pill floating over the large screenshot preview.
private struct PreviewOverlayPill: View {
    let symbol: String
    let label: String?
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                if let label {
                    Text(label)
                        .font(.system(size: 10.5, weight: .semibold))
                }
            }
            .foregroundStyle(.white.opacity(hovering ? 1 : 0.92))
            .padding(.horizontal, label == nil ? 7.5 : 9.5)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(Color.black.opacity(hovering ? 0.78 : 0.60))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(hovering ? 0.28 : 0.16), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 4, y: 1)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.93))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.2, dampingFraction: 0.8), value: hovering)
        .help(help)
    }
}

/// Compact hoverable icon button used in the collapsed screenshot strip.
private struct StripIconButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(hovering ? .primary : .secondary)
            .frame(width: 24, height: 24)
            .background(
                Circle()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.10 : 0))
            )
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.8), value: hovering)
            .animation(.spring(response: 0.16, dampingFraction: 0.76), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

/// Subtle diagonal grip mark in the bottom-right corner signalling the panel is resizable.
private struct ResizeGripIndicator: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: size.width - 1.5, y: size.height - 6.5))
            p.addLine(to: CGPoint(x: size.width - 6.5, y: size.height - 1.5))
            p.move(to: CGPoint(x: size.width - 1.5, y: size.height - 3))
            p.addLine(to: CGPoint(x: size.width - 3, y: size.height - 1.5))
            ctx.stroke(p, with: .color(.primary.opacity(0.22)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
        }
        .frame(width: 9, height: 9)
    }
}

private struct ChipButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(hovering ? 0.94 : 0.78))
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.15 : hovering ? 0.105 : 0.055)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(hovering ? 0.15 : 0.08), lineWidth: 0.75))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: hovering)
            .animation(.spring(response: 0.16, dampingFraction: 0.76), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

private struct HeaderButtonStyle: ButtonStyle {
    var tint: Color?
    var activeFill: Bool = false
    var subtleResting: Bool = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let baseFill: Color = {
            if let tint, activeFill { return tint.opacity(hovering ? 0.24 : 0.16) }
            if configuration.isPressed { return Color.primary.opacity(0.15) }
            if hovering { return Color.primary.opacity(0.10) }
            if activeFill { return Color.primary.opacity(0.08) }
            if subtleResting { return Color.primary.opacity(0.05) }
            return Color.clear
        }()

        return configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(tint ?? Color.primary.opacity(isEnabled ? (hovering ? 0.88 : 0.58) : 0.24))
            .frame(width: 26, height: 26)
            .background(Circle().fill(baseFill))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: hovering)
            .animation(.spring(response: 0.16, dampingFraction: 0.76), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

private struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4.5) {
                ForEach(0..<3, id: \.self) { index in
                    let raw = (sin(time * 4.8 - Double(index) * 0.85) + 1) * 0.5
                    let wave = raw * raw * (3 - 2 * raw)
                    Circle()
                        .fill(chromaticColors[index])
                        .frame(width: 5.5, height: 5.5)
                        .scaleEffect(0.76 + 0.38 * wave)
                        .opacity(0.38 + 0.62 * wave)
                        .offset(y: -1.4 * wave)
                }
            }
        }
    }
}

private struct LoadingBar: View {
    var accent: Color = chromaticColors[0]

    var body: some View {
        TimelineView(.animation) { timeline in
            let raw = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.55) / 1.55
            // Smooth ease-in-out glide across the hairline.
            let eased = raw < 0.5
                ? 2 * raw * raw
                : 1 - pow(-2 * raw + 2, 2) / 2
            GeometryReader { proxy in
                let barWidth = proxy.size.width * 0.48
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.clear, accent.opacity(0.65)] + chromaticColors + [.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: barWidth)
                    .offset(x: (proxy.size.width + barWidth) * eased - barWidth)
            }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - Interactive Edge & Corner Resize Overlay

/// Transparent overlay pinned directly to the visible glass border so users can drag any
/// edge or corner to resize the borderless Liquid Glass panel with native 120 Hz smoothness.
private final class PanelResizeOverlay: NSView {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1 << 0)
        static let right = Edges(rawValue: 1 << 1)
        static let top = Edges(rawValue: 1 << 2)
        static let bottom = Edges(rawValue: 1 << 3)
    }

    var onBeginResize: (() -> CGRect)?
    var onResizeTo: ((CGRect) -> Void)?
    var onEndResize: (() -> Void)?

    /// Extra overhang outside the glass border (when shadow margin > 0) so edge/corner
    /// resizing feels generous without ever overlapping inner header/composer buttons.
    var outerPad: CGFloat = 0
    private let innerEdgeThickness: CGFloat = 6
    private let innerTopCornerSize: CGFloat = 10
    private let innerBottomCornerSize: CGFloat = 14
    private var isResizing = false
    private var isShowingResizeCursor = false
    private var tracking: NSTrackingArea?

    /// Critical: prevents `isMovableByWindowBackground = true` from hijacking edge/corner drags!
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    private func edges(at localPoint: CGPoint) -> Edges {
        let w = bounds.width, h = bounds.height
        let edge = outerPad + innerEdgeThickness
        let topCorner = outerPad + innerTopCornerSize
        let bottomCorner = outerPad + innerBottomCornerSize

        if localPoint.x >= w - bottomCorner && localPoint.y <= bottomCorner { return [.right, .bottom] }
        if localPoint.x <= bottomCorner && localPoint.y <= bottomCorner { return [.left, .bottom] }
        if localPoint.x >= w - topCorner && localPoint.y >= h - topCorner { return [.right, .top] }
        if localPoint.x <= topCorner && localPoint.y >= h - topCorner { return [.left, .top] }

        var e: Edges = []
        if localPoint.x <= edge { e.insert(.left) }
        if localPoint.x >= w - edge { e.insert(.right) }
        if localPoint.y <= edge { e.insert(.bottom) }
        if localPoint.y >= h - edge { e.insert(.top) }
        return e
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return edges(at: local).isEmpty ? nil : self
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isResizing else { return }
        let local = convert(event.locationInWindow, from: nil)
        let active = edges(at: local)
        if !active.isEmpty {
            cursor(for: active).set()
            isShowingResizeCursor = true
        } else if isShowingResizeCursor {
            NSCursor.arrow.set()
            isShowingResizeCursor = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        if !isResizing && isShowingResizeCursor {
            NSCursor.arrow.set()
            isShowingResizeCursor = false
        }
    }

    private func cursor(for edges: Edges) -> NSCursor {
        if #available(macOS 15.0, *) {
            if edges == [.right, .bottom] { return .frameResize(position: .bottomRight, directions: .all) }
            if edges == [.left, .bottom] { return .frameResize(position: .bottomLeft, directions: .all) }
            if edges == [.right, .top] { return .frameResize(position: .topRight, directions: .all) }
            if edges == [.left, .top] { return .frameResize(position: .topLeft, directions: .all) }
            if edges == .left { return .frameResize(position: .left, directions: .all) }
            if edges == .right { return .frameResize(position: .right, directions: .all) }
            if edges == .top { return .frameResize(position: .top, directions: .all) }
            if edges == .bottom { return .frameResize(position: .bottom, directions: .all) }
        } else {
            if edges.contains(.left) || edges.contains(.right) { return .resizeLeftRight }
            if edges.contains(.top) || edges.contains(.bottom) { return .resizeUpDown }
        }
        return .arrow
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let activeEdges = edges(at: local)
        guard !activeEdges.isEmpty, let window, let startVisibleFrame = onBeginResize?() else { return }

        isResizing = true
        let startMouse = NSEvent.mouseLocation
        let resizeCursor = cursor(for: activeEdges)
        resizeCursor.push()

        // Native AppKit tight tracking loop: zero event lag, locked cursor, never drops mouseUp.
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            let dx = now.x - startMouse.x
            let dy = now.y - startMouse.y

            let minW: CGFloat = 380
            let minH: CGFloat = 260
            var f = startVisibleFrame

            if activeEdges.contains(.right) {
                f.size.width = max(minW, startVisibleFrame.width + dx)
            }
            if activeEdges.contains(.left) {
                let newW = max(minW, startVisibleFrame.width - dx)
                f.origin.x = startVisibleFrame.maxX - newW
                f.size.width = newW
            }
            if activeEdges.contains(.top) {
                f.size.height = max(minH, startVisibleFrame.height + dy)
            }
            if activeEdges.contains(.bottom) {
                let newH = max(minH, startVisibleFrame.height - dy)
                f.origin.y = startVisibleFrame.maxY - newH
                f.size.height = newH
            }
            onResizeTo?(f)
        }

        NSCursor.pop()
        isResizing = false
        onEndResize?()
    }
}

// MARK: - Panel

final class ResultPanel: NSPanel {
    private static var explicitMenuDepth = 0
    private static var appKitMenuDepth = 0
    private static var observersInstalled = false

    static var isPresentingModal = false
    static var lastMenuCloseTime: CFTimeInterval = 0

    static var isTrackingMenu: Bool {
        explicitMenuDepth > 0 || appKitMenuDepth > 0
    }

    static var shouldIgnoreEscapeEvents: Bool {
        isTrackingMenu || isPresentingModal || NSApp?.modalWindow != nil
    }

    static var shouldIgnoreDismissEvents: Bool {
        shouldIgnoreEscapeEvents || (CACurrentMediaTime() - lastMenuCloseTime) < 0.25
    }

    static func beginExplicitMenuTracking() {
        explicitMenuDepth += 1
    }

    static func endExplicitMenuTracking() {
        explicitMenuDepth = max(0, explicitMenuDepth - 1)
        lastMenuCloseTime = CACurrentMediaTime()
    }

    /// Tracks ALL AppKit menus (including right-click Copy/Paste context menus, Spelling/Writing
    /// Tools menus, and SwiftUI Pickers) so clicking a menu item or pressing Esc never dismisses
    /// the popover underneath.
    static func installGlobalMenuObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            appKitMenuDepth += 1
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            appKitMenuDepth = max(0, appKitMenuDepth - 1)
            lastMenuCloseTime = CACurrentMediaTime()
        }
    }

    var shadowMargin: CGFloat = 0
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Allow the transparent Liquid Glass shadow margin to overhang screen edges,
        // while keeping the visible panel header below the macOS menu bar during user drags.
        guard let targetScreen = screen ?? self.screen else { return frameRect }
        let maxAllowedTop = targetScreen.visibleFrame.maxY + shadowMargin
        if frameRect.maxY > maxAllowedTop {
            var adjusted = frameRect
            adjusted.origin.y = maxAllowedTop - frameRect.height
            return adjusted
        }
        return frameRect
    }
}

final class ResultPanelController: NSObject, NSWindowDelegate {
    let model = ResultModel()
    var onClose: (() -> Void)?

    private let panel: ResultPanel
    private let anchor: CGRect
    private let screen: NSScreen
    private let side: Side
    private var currentWidth: CGFloat = ResultPanelController.compactWidth
    private var lastRequestedHeight: CGFloat = 360
    private var settingFrame = false
    private var movedByUser = false
    private var resizedByUser = false
    private var hasShown = false
    private var closed = false

    // 120 Hz critically-damped spring frame animator (zero jitter during streaming & toggles).
    private var frameLink: CADisplayLink?
    private var targetWindowFrame: CGRect?
    private var animCurrentFrame: CGRect = .zero
    private var animVelocity: (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) = (0, 0, 0, 0)
    private var lastAnimTime: CFTimeInterval = 0

    private enum Side { case right, left, below, above }

    private static let compactWidth: CGFloat = 540
    private static let wideWidth: CGFloat = 720
    private static let gap: CGFloat = 14
    private static let maxAutoHeight: CGFloat = 680

    private let margin: CGFloat

    var frame: CGRect { panel.frame.insetBy(dx: margin, dy: margin) }
    var isKey: Bool { panel.isKeyWindow }
    var windowNumber: Int { panel.windowNumber }
    var contentView: NSView? { panel.contentView }

    init(selection: Selection) {
        anchor = selection.rect
        screen = selection.screen
        let visible = Self.usableFrame(of: selection.screen)

        if anchor.maxX + Self.gap + Self.compactWidth <= visible.maxX {
            side = .right
        } else if anchor.minX - Self.gap - Self.compactWidth >= visible.minX {
            side = .left
        } else if anchor.minY - visible.minY >= visible.maxY - anchor.maxY {
            side = .below
        } else {
            side = .above
        }

        if #available(macOS 26.0, *) { margin = 44 } else { margin = 0 }
        panel = ResultPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.compactWidth + margin * 2, height: 360 + margin * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        model.onClose = { [weak self] in self?.close() }
        model.onIdealHeight = { [weak self] height in self?.autoLayout(height: height) }
        model.onWidthToggle = { [weak self] wide in
            guard let self else { return }
            self.currentWidth = wide ? Self.wideWidth : Self.compactWidth
            self.resizedByUser = false
            self.layout(height: max(self.frame.height, self.lastRequestedHeight), animated: true)
        }

        panel.shadowMargin = margin
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 380 + margin * 2, height: 260 + margin * 2)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.model.isLoading {
                self.model.onStop?()
            } else {
                self.close()
            }
        }

        let host = NSHostingView(rootView: ResultView(model: model))
        host.sizingOptions = []
        let background = Self.makeBackground(for: host)
        let container = NSView(frame: panel.contentLayoutRect)
        container.wantsLayer = true

        background.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(background)

        let outerPad = min(margin, 4)
        let resizeOverlay = PanelResizeOverlay()
        resizeOverlay.outerPad = outerPad
        resizeOverlay.translatesAutoresizingMaskIntoConstraints = false
        resizeOverlay.onBeginResize = { [weak self] in
            guard let self else { return .zero }
            self.stopFrameAnimation()
            self.resizedByUser = true
            self.movedByUser = true
            self.panel.isMovableByWindowBackground = false
            return self.frame
        }
        resizeOverlay.onResizeTo = { [weak self] newVisible in
            self?.applyManualResize(newVisible)
        }
        resizeOverlay.onEndResize = { [weak self] in
            guard let self else { return }
            self.panel.isMovableByWindowBackground = true
            if self.margin == 0 { self.panel.invalidateShadow() }
        }
        container.addSubview(resizeOverlay)

        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: margin),
            background.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -margin),
            background.topAnchor.constraint(equalTo: container.topAnchor, constant: margin),
            background.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -margin),

            resizeOverlay.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: -outerPad),
            resizeOverlay.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: outerPad),
            resizeOverlay.topAnchor.constraint(equalTo: background.topAnchor, constant: -outerPad),
            resizeOverlay.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: outerPad),
        ])

        panel.contentView = container
        if margin > 0 { panel.hasShadow = false }
    }

    deinit {
        stopFrameAnimation()
    }

    private static func makeBackground(for content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = ResultView.cornerRadius
            // Balanced tint lets native macOS Liquid Glass refraction shine cleanly while keeping text crisp.
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.54)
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
        layout(height: lastRequestedHeight, animated: false)
        hasShown = true
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.12 : 0.22
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = 1
        }
        guard !reduceMotion, let layer = panel.contentView?.layer else { return }
        let scale: CGFloat = 0.95
        let size = panel.frame.size
        var offset = CGSize.zero
        switch side {
        case .right: offset.width = -10
        case .left: offset.width = 10
        case .below: offset.height = 10
        case .above: offset.height = -10
        }
        var start = CATransform3DMakeTranslation(size.width * (1 - scale) / 2 + offset.width,
                                                 size.height * (1 - scale) / 2 + offset.height, 0)
        start = CATransform3DScale(start, scale, scale, 1)
        let pop = CASpringAnimation(keyPath: "transform")
        pop.fromValue = start
        pop.toValue = CATransform3DIdentity
        pop.mass = 1
        pop.stiffness = 340
        pop.damping = 28
        pop.duration = pop.settlingDuration
        layer.add(pop, forKey: "pop")

        if margin == 0 {
            let panel = panel
            DispatchQueue.main.asyncAfter(deadline: .now() + pop.duration + 0.04) { panel.invalidateShadow() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        stopFrameAnimation()
        let panel = panel
        panel.ignoresMouseEvents = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion, let layer = panel.contentView?.layer {
            let scale: CGFloat = 0.965
            let size = panel.frame.size
            var end = CATransform3DMakeTranslation(size.width * (1 - scale) / 2,
                                                   size.height * (1 - scale) / 2 - 4, 0)
            end = CATransform3DScale(end, scale, scale, 1)
            let shrink = CABasicAnimation(keyPath: "transform")
            shrink.fromValue = layer.presentation()?.transform ?? CATransform3DIdentity
            shrink.toValue = end
            shrink.duration = 0.16
            shrink.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "dismiss")
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0.10 : 0.16
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            panel.contentView?.layer?.removeAnimation(forKey: "dismiss")
        })
        onClose?()
    }

    func contains(_ point: CGPoint) -> Bool {
        !closed && panel.isVisible && frame.insetBy(dx: -6, dy: -6).contains(point)
    }

    func windowDidMove(_ notification: Notification) {
        if !settingFrame, NSEvent.pressedMouseButtons & 1 != 0 {
            movedByUser = true
            stopFrameAnimation()
        }
    }

    private static func usableFrame(of screen: NSScreen) -> CGRect {
        screen.visibleFrame.insetBy(dx: 10, dy: 10)
    }

    private func applyManualResize(_ desiredVisible: CGRect) {
        guard !closed else { return }
        let visible = Self.usableFrame(of: panel.screen ?? screen)
        var clamped = desiredVisible
        clamped.size.width = min(max(clamped.width.rounded(), 380), visible.width)
        clamped.size.height = min(max(clamped.height.rounded(), 260), visible.height)
        clamped.origin.x = min(max(clamped.minX.rounded(), visible.minX), visible.maxX - clamped.width)
        clamped.origin.y = min(max(clamped.minY.rounded(), visible.minY), visible.maxY - clamped.height)
        currentWidth = clamped.width
        lastRequestedHeight = clamped.height

        let windowFrame = clamped.insetBy(dx: -margin, dy: -margin)
        guard windowFrame != panel.frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        settingFrame = true
        panel.setFrame(windowFrame, display: true, animate: false)
        settingFrame = false
        CATransaction.commit()
    }

    private func autoLayout(height requested: CGFloat) {
        guard !resizedByUser else { return }
        layout(height: requested, animated: hasShown)
    }

    private func layout(height requested: CGFloat, animated: Bool) {
        guard !closed, requested > 0 else { return }
        lastRequestedHeight = requested
        let visible = Self.usableFrame(of: movedByUser ? (panel.screen ?? screen) : screen)
        let width = min(currentWidth, visible.width)
        let cap = min(Self.maxAutoHeight, visible.height)
        let height = max(260, min(requested.rounded(.up), cap))
        var frame = CGRect(x: 0, y: 0, width: width, height: height)

        if movedByUser {
            // Keep top-left corner anchored smoothly during height/width changes.
            let ref = (targetWindowFrame ?? panel.frame).insetBy(dx: margin, dy: margin)
            frame.origin = CGPoint(x: ref.minX, y: ref.maxY - height)
        } else {
            switch side {
            case .right:
                frame.origin = CGPoint(x: anchor.maxX + Self.gap, y: anchor.maxY - height)
            case .left:
                frame.origin = CGPoint(x: anchor.minX - Self.gap - width, y: anchor.maxY - height)
            case .below:
                frame.origin = CGPoint(x: anchor.midX - width / 2, y: anchor.minY - Self.gap - height)
            case .above:
                frame.origin = CGPoint(x: anchor.midX - width / 2, y: anchor.maxY + Self.gap)
            }
        }
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)

        let windowFrame = frame.insetBy(dx: -margin, dy: -margin)
        guard windowFrame != (targetWindowFrame ?? panel.frame) else { return }

        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stopFrameAnimation()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            settingFrame = true
            panel.setFrame(windowFrame, display: true, animate: false)
            settingFrame = false
            CATransaction.commit()
            if margin == 0 { panel.invalidateShadow() }
            return
        }

        animateFrame(to: windowFrame)
    }

    private func animateFrame(to target: CGRect) {
        targetWindowFrame = target
        if frameLink == nil {
            animCurrentFrame = panel.frame
            animVelocity = (0, 0, 0, 0)
            lastAnimTime = CACurrentMediaTime()
            if let view = panel.contentView {
                let link = view.displayLink(target: self, selector: #selector(stepFrameAnimation(_:)))
                link.add(to: .main, forMode: .common)
                frameLink = link
            }
        }
    }

    private func stopFrameAnimation() {
        frameLink?.invalidate()
        frameLink = nil
        targetWindowFrame = nil
        animVelocity = (0, 0, 0, 0)
    }

    /// Critically-damped spring (ζ = 1.0, ω = 24) stepped at native ProMotion refresh rate.
    @objc private func stepFrameAnimation(_ link: CADisplayLink) {
        guard !closed, let target = targetWindowFrame else {
            stopFrameAnimation()
            return
        }
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastAnimTime, 1.0 / 240.0), 1.0 / 30.0))
        lastAnimTime = now

        let omega: CGFloat = 24.0
        func step(_ x: inout CGFloat, _ v: inout CGFloat, target t: CGFloat) {
            let f = x - t
            let accel = -(omega * omega) * f - 2.0 * omega * v
            v += accel * dt
            x += v * dt
        }

        var x = animCurrentFrame.origin.x
        var y = animCurrentFrame.origin.y
        var w = animCurrentFrame.size.width
        var h = animCurrentFrame.size.height

        step(&x, &animVelocity.x, target: target.origin.x)
        step(&y, &animVelocity.y, target: target.origin.y)
        step(&w, &animVelocity.w, target: target.size.width)
        step(&h, &animVelocity.h, target: target.size.height)

        animCurrentFrame = CGRect(x: x, y: y, width: w, height: h)

        let settled = abs(x - target.origin.x) < 0.35
            && abs(y - target.origin.y) < 0.35
            && abs(w - target.size.width) < 0.35
            && abs(h - target.size.height) < 0.35
            && abs(animVelocity.x) < 2.0
            && abs(animVelocity.y) < 2.0
            && abs(animVelocity.w) < 2.0
            && abs(animVelocity.h) < 2.0

        let applied = settled ? target : CGRect(
            x: x.rounded(),
            y: y.rounded(),
            width: max(w.rounded(), 380 + margin * 2),
            height: max(h.rounded(), 260 + margin * 2)
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        settingFrame = true
        panel.setFrame(applied, display: true, animate: false)
        settingFrame = false
        CATransaction.commit()

        if settled {
            stopFrameAnimation()
            if margin == 0 { panel.invalidateShadow() }
        }
    }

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
