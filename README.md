# Circle to Search for macOS

A menu bar utility that lets you circle anything on screen and get an answer from
Claude right next to it. It talks to the local [Claude Code](https://claude.com/claude-code)
CLI, so it uses the account you are already signed in to.

## How it works

1. Hold **§** and move the pointer around something. No click needed.
2. Let go of **§**. The lasso snaps into a frame and that region is captured.
3. A small popover appears beside the frame and streams Claude's answer.

From the popover you can copy the answer, ask a follow-up about the same
screenshot, or close it with **Esc** or a click outside.

A quick tap of § still types §, and Shift, ⌘, ⌃ or ⌥ with § are left alone.
**Esc** cancels a lasso in progress.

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

On first launch the app asks for two permissions in System Settings → Privacy & Security:

- **Accessibility**, to detect the § key and follow the pointer while it is held
- **Screen & System Audio Recording**, to capture the region you circled

macOS ties these grants to the code signature. If you have an Apple Development
certificate, `build.sh` signs with it and the grants survive rebuilds. Otherwise
the app is signed ad hoc and macOS asks again after every rebuild.

## Configuration

The model and effort level are constants at the top of
[`Sources/ClaudeSession.swift`](Sources/ClaudeSession.swift) (Claude Sonnet 5.5, medium effort
by default). The trigger key is looked up by the character it types, in
[`Sources/EventTap.swift`](Sources/EventTap.swift).

## Privacy

Only the region you circle is captured, at the moment you release the key. It is
written to a temporary PNG, sent to Claude through the `claude` CLI, and deleted
when the popover closes. Claude runs with all tools disabled, so it can only look
at the image and reply. The conversations are not saved to your Claude Code history.

## Source layout

| File | Role |
| --- | --- |
| `EventTap.swift` | Global key and pointer listener, gesture state machine |
| `Overlay.swift`, `TrailView.swift` | Transparent overlay windows and all drawing and animation |
| `ScreenCapture.swift` | Region capture with ScreenCaptureKit |
| `ClaudeSession.swift` | Runs the `claude` CLI and parses its streamed output |
| `ResultPanel.swift`, `Markdown.swift` | The answer popover and its Markdown renderer |
| `Permissions.swift` | First-launch permission guide |
| `AppDelegate.swift` | Menu bar item and wiring |

## License

[MIT](LICENSE)
