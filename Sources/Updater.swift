import AppKit
import SwiftUI

/// Keeps the app on the newest version of its GitHub repository.
///
/// `build.sh` stamps every build with the git commit it was made from and the
/// repository it belongs to. At launch (and every few hours) the app asks GitHub
/// how many commits that commit is behind the default branch. If it is behind, the
/// gesture is switched off and an "Update required" window stays up until the
/// source has been pulled and rebuilt, which the window can do with one click.
///
/// The check is deliberately forgiving in every other case: builds from modified
/// or unpushed source are treated as development builds, and if GitHub cannot be
/// reached the app simply carries on.
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case unknown
        case current
        case development
        case required(behind: Int)
    }

    @Published private(set) var state: State = .unknown
    @Published private(set) var isChecking = false
    @Published private(set) var statusNote: String?
    @Published private(set) var isUpdating = false
    @Published private(set) var updateFailed = false
    @Published private(set) var log = ""

    var onStateChange: ((State) -> Void)?

    let commit: String
    let isDirty: Bool
    let repository: String
    let sourceDirectory: String?

    private var logTimer: Timer?
    private let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("CircleToSearch-update.log")

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        var commit = info["CTSCommit"] as? String ?? ""
        var dirty = info["CTSDirty"] as? Bool ?? false
        // `--commit <sha>` pretends to be an older build; used to exercise the update flow.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--commit"), index + 1 < arguments.count {
            commit = arguments[index + 1]
            dirty = false
        }
        self.commit = commit
        self.isDirty = dirty
        self.repository = info["CTSRepository"] as? String ?? ""
        let source = info["CTSSourceDirectory"] as? String
        self.sourceDirectory = source?.isEmpty == false ? source : nil
    }

    var versionDescription: String {
        guard !commit.isEmpty else { return "Unversioned build" }
        return String(commit.prefix(7)) + (isDirty ? " (modified)" : "")
    }

    var isUpdateRequired: Bool {
        if case .required = state { return true }
        return false
    }

    /// Pulling and rebuilding needs the original clone to still be where it was built.
    var canUpdateAutomatically: Bool {
        guard let sourceDirectory else { return false }
        let files = FileManager.default
        return files.fileExists(atPath: sourceDirectory + "/.git") && files.isExecutableFile(atPath: sourceDirectory + "/build.sh")
    }

    private var buildCommand: String {
        "./build.sh " + (Bundle.main.bundlePath.hasPrefix("/Applications/") ? "install" : "run")
    }

    var manualCommand: String {
        let directory = sourceDirectory.map { "cd \(Self.quote($0)) && " } ?? ""
        return "\(directory)git pull && \(buildCommand)"
    }

    private static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Checking

    func check(userInitiated: Bool = false) {
        guard !isChecking, !isUpdating else { return }
        guard !commit.isEmpty, !repository.isEmpty else {
            return finish(.development, note: "This build carries no version information, so it cannot check for updates.")
        }
        guard !isDirty else {
            return finish(.development, note: "Built from modified source. Update checks are off for this build.")
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/compare/\(commit)...HEAD") else { return }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("CircleToSearch", forHTTPHeaderField: "User-Agent")

        isChecking = true
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false
                switch status {
                case 200:
                    // base = this build, head = the default branch: "ahead_by" is how far we are behind.
                    let behind = body?["ahead_by"] as? Int ?? 0
                    if behind > 0 {
                        self.finish(.required(behind: behind), note: "\(behind) newer commit\(behind == 1 ? "" : "s") on GitHub.")
                    } else {
                        self.finish(.current, note: "You have the newest version.")
                    }
                case 404:
                    self.finish(.development, note: "This build is not on GitHub (local or unpushed changes).")
                default:
                    // Offline or rate-limited: never lock anyone out because of that.
                    if userInitiated { self.statusNote = "Could not reach GitHub. Try again later." }
                }
            }
        }.resume()
    }

    private func finish(_ newState: State, note: String) {
        statusNote = note
        guard newState != state else { return }
        state = newState
        onStateChange?(newState)
    }

    // MARK: Updating

    /// Runs `git pull` and the build script in the original clone. The build script
    /// quits this app and launches the new one, so on success this never returns.
    func updateNow() {
        guard canUpdateAutomatically, !isUpdating, let sourceDirectory else { return }
        isUpdating = true
        updateFailed = false
        log = ""
        FileManager.default.createFile(atPath: logURL.path, contents: nil)

        // Output goes to a file rather than a pipe so the script keeps running after
        // the build script has quit this app.
        let script = "cd \(Self.quote(sourceDirectory)) && git pull --ff-only && \(buildCommand)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "( \(script) ) > \(Self.quote(logURL.path)) 2>&1"]
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.readLog()
                self.logTimer?.invalidate()
                self.isUpdating = false
                self.updateFailed = status != 0
                // The build script normally quits this copy and opens the new one. If
                // this copy is somehow still here after a successful build, swap it out.
                if status == 0 { self.relaunch() }
            }
        }
        do {
            try process.run()
        } catch {
            isUpdating = false
            updateFailed = true
            log = "Could not start the update: \(error.localizedDescription)"
            return
        }
        logTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.readLog() }
    }

    private func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \(Self.quote(Bundle.main.bundlePath))"]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func readLog() {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8), text != log else { return }
        log = text
    }
}

// MARK: - Window

struct UpdateView: View {
    @ObservedObject var updater = Updater.shared
    @State private var copied = false

    private var behind: Int {
        if case .required(let behind) = updater.state { return behind }
        return 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Update required").font(.system(size: 17, weight: .semibold))
                    Text("A newer version of Circle to Search is on GitHub (\(behind) commit\(behind == 1 ? "" : "s") ahead of yours). "
                        + "The gesture is switched off until this copy is updated.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if updater.isUpdating || !updater.log.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        Text(updater.log.isEmpty ? "Starting…" : updater.log)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                            .id("log")
                    }
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .onChange(of: updater.log) { scroll.scrollTo("log", anchor: .bottom) }
                }
            }

            if updater.updateFailed || !updater.canUpdateAutomatically {
                VStack(alignment: .leading, spacing: 6) {
                    Text(updater.updateFailed ? "The automatic update did not finish. Run this in Terminal instead:"
                                              : "Run this in the folder where you cloned the project:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(updater.manualCommand)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(updater.manualCommand, forType: .string)
                            copied = true
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
            }

            HStack {
                if updater.isUpdating {
                    ProgressView().controlSize(.small)
                    Text("Pulling and rebuilding…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                if updater.canUpdateAutomatically {
                    Button(updater.updateFailed ? "Try Again" : "Update Now") { updater.updateNow() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(updater.isUpdating)
                } else {
                    Button("Check Again") { updater.check(userInitiated: true) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class UpdateWindowController {
    private var window: NSWindow?

    var contentView: NSView? { window?.contentView }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: UpdateView())
            let window = NSWindow(contentViewController: host)
            // No close button: the only ways out are updating or quitting.
            window.styleMask = [.titled, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.title = ""
            window.level = .floating
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
    }
}
