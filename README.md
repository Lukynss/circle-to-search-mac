# Circle to Search for macOS

A menu bar utility that lets you circle anything on screen, preview the crop, choose
any AI model, and get an answer right next to it. Works out of the box with local CLIs
(**Claude Code**, **Codex CLI**, **Gemini CLI**) as well as direct APIs (**Anthropic**,
**OpenAI**, **Google Gemini**, and **Ollama / OpenAI-compatible** local servers).

## How it works

1. Hold **§** and move the pointer around something. Hold **Shift** while dragging for a crisp rectangle.
2. Let go of **§**. The selection snaps into a high-contrast frame and that region is captured.
3. A popover appears beside the frame with a **preview of the captured screenshot** first:
   - Press **Enter** on an empty box for a quick automatic answer, or type your own question first.
   - Switch **AI provider / model / effort** right inside the popover header.
   - Copy or save the screenshot, or run local **Copy text** OCR without calling AI at all.

Double-tap **§** instead to capture the whole window under the pointer.

A quick tap of § still types §, and modifiers are left alone (or can be used in a custom shortcut).
**Esc** cancels a lasso, stops streaming generation, or closes the popover.

### In the popover

- **Model & Provider selector**: switch between Claude Code, Codex CLI, Gemini CLI, Anthropic API, OpenAI API, Gemini API, or Ollama/Custom directly in the header.
- **Screenshot preview**: inspect the crop, expand/collapse it, copy image (`⌘⇧I`), or save PNG.
- **Quick actions** (`⌘1`–`⌘5`): customizable chips (Translate, Explain, Summarize, Search web, plus your own prompts in Settings) and on-device **Copy text** OCR (`⌘⇧C`).
- **Stop & Retry**: cancel streaming mid-answer or retry on error without re-circling.
- **Pin** (`⌘P`) keeps popovers open even when you circle new regions (supports multiple pinned popovers).
- **Wider view** toggles between compact (`440pt`) and wide (`600pt`) layout for code & tables.

### In the menu bar

- **Capture Region / Lasso / Quick OCR** triggers captures directly from the menu.
- **Recent** reopens past answers (optionally persisted across restarts), and you can keep asking about them.
- **Settings…** configures Workflow (preview-before-send vs instant), AI Providers & API keys, custom Quick Actions, trigger key/combo, double-tap, haptics, and launch at login.

## Requirements

- macOS 14 or later
- Xcode command line tools (for `swiftc`)
- [Claude Code](https://claude.com/claude-code) installed and signed in (`claude` on your `PATH`)

## Build and run

```bash
./build.sh run
```

Other commands:

| Command | What it does |
| --- | --- |
| `./build.sh` | Build into `./build` |
| `./build.sh run` | Build, then launch |
| `./build.sh demo` | Build, then play a scripted lasso and Claude round-trip (needs no permissions) |
| `./build.sh install` | Build, copy to `/Applications`, launch from there |
| `./build.sh test` | Build and run the unit test suite |

On first launch the app asks for two permissions in System Settings → Privacy & Security:

- **Accessibility**, to detect the trigger key and follow the pointer while it is held
- **Screen & System Audio Recording**, to capture the region you circled

macOS ties these grants to the code signature. If you have an Apple Development
certificate, `build.sh` signs with it and the grants survive rebuilds. Otherwise
the app is signed ad hoc and macOS asks again after every rebuild.

## Updates

The app compares the commit it was built from with this repository on GitHub, at
launch and every few hours. If the build is behind, the gesture is switched off
and an **Update required** window offers **Update Now**, which runs
`git pull --ff-only` in the folder the app was built from, rebuilds and relaunches.
If that folder is gone, the window shows the commands to run instead.

Builds made from modified or unpushed source are treated as development builds
and are never blocked. If GitHub cannot be reached, the app keeps working.

## Privacy

Only the region you circle is captured, at the moment you release the key. It is
written to a temporary PNG, sent to Claude through the `claude` CLI, and the file
is deleted when the popover closes. The only tool Claude is given is web search,
so it can look at the image, search when you ask, and reply; it cannot read or
change anything on your Mac. The conversations are not saved to your Claude Code
history.

Recent answers and their screenshots are kept in memory so they can be reopened,
and are gone when the app quits. Copy text runs on your Mac. The update check
sends GitHub the commit hash of your build and nothing else.

## Source layout

| File | Role |
| --- | --- |
| `EventTap.swift` | Global key and pointer listener, gesture state machine |
| `Overlay.swift`, `TrailView.swift` | Transparent overlay windows and all drawing and animation |
| `ScreenCapture.swift` | Region capture with ScreenCaptureKit |
| `ClaudeSession.swift`, `AIProviders.swift` | `AISession` protocol + Claude/Codex/Gemini CLIs and direct Anthropic/OpenAI/Gemini/Ollama streaming APIs |
| `ResultPanel.swift`, `Markdown.swift` | The answer popover and its Markdown renderer |
| `Permissions.swift` | First-launch permission guide |
| `Settings.swift` | Preferences and the settings window |
| `Updater.swift` | Version check against GitHub and the update window |
| `Extras.swift` | On-device text recognition, recent answers, window lookup |
| `AppDelegate.swift` | Menu bar item and wiring |

The app icon is drawn by [`tools/make-icon.swift`](tools/make-icon.swift) into
`Resources/AppIcon.icns`; run `swift tools/make-icon.swift` to regenerate it.

## License

[MIT](LICENSE)
