import AppKit
import QuartzCore
import SwiftUI

/// Short 3-step Liquid Glass + chromatic onboarding window.
struct OnboardingView: View {
    @ObservedObject var permissions: PermissionsModel
    @ObservedObject var settings = AppSettings.shared
    var onFinish: () -> Void
    var onOpenSettings: () -> Void

    @State private var step = 0
    @State private var primaryHover = false

    static let cornerRadius: CGFloat = 26
    private let totalSteps = 3

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: step indicator + close button
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<totalSteps, id: \.self) { index in
                        Capsule()
                            .fill(
                                index == step
                                    ? AnyShapeStyle(LinearGradient(colors: [chromaticColors[0], chromaticColors[2]], startPoint: .leading, endPoint: .trailing))
                                    : AnyShapeStyle(Color.primary.opacity(index < step ? 0.35 : 0.14))
                            )
                            .frame(width: index == step ? 22 : 7, height: 6)
                            .animation(.spring(response: 0.32, dampingFraction: 0.8), value: step)
                    }
                }
                Spacer()
                Button {
                    settings.hasCompletedOnboarding = true
                    onFinish()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help(L10n.t("Skip onboarding", cs: "Přeskočit průvodce"))
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 8)

            // Step content
            ZStack {
                if step == 0 {
                    welcomeStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 18)),
                            removal: .opacity.combined(with: .offset(x: -18))
                        ))
                } else if step == 1 {
                    setupStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 18)),
                            removal: .opacity.combined(with: .offset(x: -18))
                        ))
                } else {
                    readyStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 18)),
                            removal: .opacity.combined(with: .offset(x: -18))
                        ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: step)

            // Footer navigation
            HStack(spacing: 10) {
                if step > 0 {
                    Button {
                        step -= 1
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(L10n.t("Back", cs: "Zpět"))
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                } else {
                    // Quick language switcher right on the first screen
                    languageQuickToggle
                }

                Spacer()

                Button {
                    if step < totalSteps - 1 {
                        step += 1
                    } else {
                        settings.hasCompletedOnboarding = true
                        onFinish()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(step < totalSteps - 1
                             ? L10n.t("Continue", cs: "Pokračovat")
                             : L10n.t("Start Searching", cs: "Začít používat"))
                            .font(.system(size: 13, weight: .semibold))
                        Image(systemName: step < totalSteps - 1 ? "arrow.right" : "sparkles")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(
                        Capsule()
                            .fill(LinearGradient(
                                colors: [chromaticColors[0], chromaticColors[1], chromaticColors[2]],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                            .shadow(color: chromaticColors[1].opacity(primaryHover ? 0.50 : 0.30), radius: primaryHover ? 12 : 7, y: 2)
                    )
                }
                .buttonStyle(.plain)
                .onHover { primaryHover = $0 }
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: primaryHover)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 20)
            .padding(.top, 10)
        }
        .frame(width: 492, height: 500)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.36), Color.white.opacity(0.10), Color.white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
                .allowsHitTesting(false)
        )
    }

    // MARK: Step 1 — Welcome & Gesture

    private var welcomeStep: some View {
        VStack(spacing: 18) {
            OnboardingHeroOrb()
                .frame(height: 92)
                .padding(.top, 4)

            VStack(spacing: 6) {
                Text(L10n.t("Circle to Search for Mac", cs: "Circle to Search pro Mac"))
                    .font(.system(size: 21, weight: .bold))
                Text(L10n.t(
                    "Circle anything on your screen, inspect the preview, and ask any AI right next to it.",
                    cs: "Zakroužkuj cokoliv na obrazovce, prohlédni si náhled a zeptej se libovolné AI hned vedle."
                ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .padding(.horizontal, 18)
            }

            VStack(spacing: 8) {
                gestureRow(
                    key: settings.triggerLabel,
                    title: L10n.t("Hold & circle anything", cs: "Podrž a zakroužkuj cokoliv"),
                    detail: L10n.t("Captures the region and opens the preview card", cs: "Zachytí oblast a otevře náhledovou kartu")
                )
                gestureRow(
                    key: "⇧",
                    title: L10n.t("Hold Shift for a crisp rectangle", cs: "Podrž Shift pro přesný obdélník"),
                    detail: L10n.t("Clean rounded marquee while drawing", cs: "Čistý zaoblený výběr během kreslení")
                )
                gestureRow(
                    key: "\(settings.triggerLabel)\(settings.triggerLabel)",
                    title: L10n.t("Double-tap for full window", cs: "Dvojklik pro celé okno"),
                    detail: L10n.t("Instantly grabs the window under your pointer", cs: "Okamžitě zachytí okno pod kurzorem")
                )
            }
            .padding(.horizontal, 22)
        }
    }

    // MARK: Step 2 — Quick Setup (Language, AI, Permissions)

    private var setupStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("Quick Setup", cs: "Rychlé nastavení"))
                    .font(.system(size: 19, weight: .bold))
                Text(L10n.t(
                    "Choose your language, favorite AI model, and make sure permissions are ready.",
                    cs: "Vyber si jazyk, oblíbený AI model a zkontroluj oprávnění macOS."
                ))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            // AI Provider + Model card
            VStack(spacing: 10) {
                HStack {
                    Label(L10n.t("AI Engine", cs: "AI Model"), systemImage: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Picker("", selection: $settings.provider) {
                        ForEach(AIProvider.allCases) { p in Text(p.displayName).tag(p) }
                    }
                    .labelsHidden()
                    .frame(width: 155)
                }

                Divider().opacity(0.35)

                HStack {
                    Text(L10n.t("Model", cs: "Model"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $settings.model) {
                        ForEach(settings.provider.presetModels) { c in Text(c.name).tag(c.id) }
                        if !settings.provider.presetModels.contains(where: { $0.id == settings.model }) {
                            Text(settings.model).tag(settings.model)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 155)
                }

                Divider().opacity(0.35)

                HStack {
                    Text(L10n.t("Language", cs: "Jazyk"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $settings.language) {
                        Text(L10n.t("Auto (System)", cs: "Automaticky (Systém)")).tag("system")
                        Text("Čeština").tag("cs")
                        Text("English").tag("en")
                    }
                    .labelsHidden()
                    .frame(width: 155)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))

            // Permissions card
            VStack(spacing: 0) {
                permissionRow(
                    granted: permissions.accessibility,
                    title: L10n.t("Accessibility", cs: "Zpřístupnění (Accessibility)"),
                    detail: L10n.t("Needed for the \(settings.triggerLabel) trigger gesture", cs: "Potřeba pro gesto klávesou \(settings.triggerLabel)"),
                    action: Permissions.requestAccessibility
                )
                Divider().opacity(0.35).padding(.leading, 38)
                permissionRow(
                    granted: permissions.screenRecording,
                    title: L10n.t("Screen Recording", cs: "Záznam obrazovky"),
                    detail: L10n.t("Captures only what you circle", cs: "Snímá jen vybraný výřez"),
                    action: Permissions.requestScreenRecording
                )
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))

            if permissions.needsRelaunch {
                HStack {
                    Text(L10n.t("Restart needed for Screen Recording.", cs: "Pro aktivaci záznamu obrazovky je nutný restart."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.t("Relaunch", cs: "Restartovat"), action: Permissions.relaunch)
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 22)
    }

    // MARK: Step 3 — Ready & Shortcuts

    private var readyStep: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: chromaticColors.map { $0.opacity(0.24) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 68, height: 68)
                    .blur(radius: 10)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [chromaticColors[0], chromaticColors[2]], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .padding(.top, 8)

            VStack(spacing: 5) {
                Text(L10n.t("You're all set", cs: "Vše je připraveno"))
                    .font(.system(size: 21, weight: .bold))
                Text(L10n.t(
                    "Switch models anytime right inside the popover. Here are the handiest shortcuts:",
                    cs: "Model přepneš kdykoliv přímo v okně. Tady jsou nejšikovnější zkratky:"
                ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                shortcutCard("⏎", L10n.t("Quick answer", cs: "Rychlá odpověď"), L10n.t("Enter on empty box", cs: "Enter na prázdném poli"))
                shortcutCard("⌘1–4", L10n.t("Quick actions", cs: "Rychlé akce"), L10n.t("Translate, Explain…", cs: "Přeložit, Vysvětlit…"))
                shortcutCard("⌘P", L10n.t("Pin window", cs: "Připnout okno"), L10n.t("Keep open side-by-side", cs: "Nechat otevřené vedle"))
                shortcutCard("Esc", L10n.t("Stop or close", cs: "Zastavit / zavřít"), L10n.t("Instant dismiss", cs: "Okamžité zavření"))
            }
            .padding(.horizontal, 22)

            Button(L10n.t("Open Full Settings…", cs: "Otevřít celé Nastavení…")) {
                settings.hasCompletedOnboarding = true
                onFinish()
                onOpenSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
        }
    }

    // MARK: Building blocks

    private var languageQuickToggle: some View {
        HStack(spacing: 3) {
            langPill("Auto", id: "system")
            langPill("CZ", id: "cs")
            langPill("EN", id: "en")
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }

    private func langPill(_ label: String, id: String) -> some View {
        let active = settings.language == id
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                settings.language = id
            }
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(active ? Color.primary.opacity(0.12) : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func gestureRow(key: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(key)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }

    private func permissionRow(granted: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 16))
                .foregroundStyle(granted ? Color.green : Color.orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button(L10n.t("Grant…", cs: "Povolit…"), action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func shortcutCard(_ key: String, _ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(key)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }
}

/// Animated chromatic selection preview orb for the onboarding welcome step.
private struct OnboardingHeroOrb: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let angle = timeline.date.timeIntervalSinceReferenceDate * 42
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        AngularGradient(
                            colors: chromaticColors + [chromaticColors[0]],
                            center: .center,
                            angle: .degrees(angle)
                        )
                    )
                    .frame(width: 116, height: 74)
                    .blur(radius: 16)
                    .opacity(0.45)

                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 112, height: 70)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                AngularGradient(
                                    colors: chromaticColors + [chromaticColors[0]],
                                    center: .center,
                                    angle: .degrees(angle)
                                ),
                                lineWidth: 2.2
                            )
                    )
                    .overlay(
                        Image(systemName: "lasso.badge.sparkles")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.92))
                    )
            }
        }
    }
}

// MARK: - Liquid Glass Onboarding Window Controller

private final class OnboardingPanel: NSPanel {
    var shadowMargin: CGFloat = 0
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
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

final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var panel: OnboardingPanel?
    private let permissions = PermissionsModel()
    var onOpenSettings: (() -> Void)?

    func show() {
        permissions.startPolling()
        if let existing = panel {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let margin: CGFloat = {
            if #available(macOS 26.0, *) { return 40 }
            return 0
        }()
        let contentW: CGFloat = 492
        let contentH: CGFloat = 500

        let window = OnboardingPanel(
            contentRect: NSRect(x: 0, y: 0, width: contentW + margin * 2, height: contentH + margin * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.shadowMargin = margin
        window.isFloatingPanel = true
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = (margin == 0)
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.onCancel = { [weak self] in
            AppSettings.shared.hasCompletedOnboarding = true
            self?.close()
        }

        let view = OnboardingView(
            permissions: permissions,
            onFinish: { [weak self] in self?.close() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []

        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = OnboardingView.cornerRadius
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.54)
            glass.contentView = host
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = OnboardingView.cornerRadius
            effect.layer?.masksToBounds = true
            host.frame = effect.bounds
            host.autoresizingMask = [.width, .height]
            effect.addSubview(host)
            background = effect
        }

        let container = NSView(frame: window.contentLayoutRect)
        container.wantsLayer = true
        background.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: margin),
            background.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -margin),
            background.topAnchor.constraint(equalTo: container.topAnchor, constant: margin),
            background.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -margin),
        ])
        window.contentView = container
        window.center()

        self.panel = window
        window.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.12 : 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            window.animator().alphaValue = 1
        }
        if !reduceMotion, let layer = container.layer {
            let scale: CGFloat = 0.94
            let size = window.frame.size
            var start = CATransform3DMakeTranslation(size.width * (1 - scale) / 2, size.height * (1 - scale) / 2 - 8, 0)
            start = CATransform3DScale(start, scale, scale, 1)
            let pop = CASpringAnimation(keyPath: "transform")
            pop.fromValue = start
            pop.toValue = CATransform3DIdentity
            pop.mass = 1
            pop.stiffness = 320
            pop.damping = 27
            pop.duration = pop.settlingDuration
            layer.add(pop, forKey: "pop")
        }
    }

    func close() {
        permissions.stopPolling()
        guard let window = panel else { return }
        panel = nil
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            window.animator().alphaValue = 0
        }, completionHandler: {
            window.orderOut(nil)
        })
    }

    func windowWillClose(_ notification: Notification) {
        permissions.stopPolling()
        panel = nil
    }
}
