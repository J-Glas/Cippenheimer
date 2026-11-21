# Cippenheimer — Agent Architecture & Contracts

Cippenheimer is a native macOS clipboard manager inspired by Paste (https://pasteapp.io/).
It is written in Swift using AppKit/SwiftUI-compatible views and is packaged as a
menu-bar / background application (`LSUIElement = true`, `.accessory` activation policy).

## Hard rules

1. **English only in source code.** Every comment, doc comment, log message, and test
   description in code must be written in English. User-facing strings may be localized later.
2. **No macOS permission prompts.**
   - The global shortcut must use the Carbon `RegisterEventHotKey` API. Never use
     `CGEventTap`, `NSEvent.addGlobalMonitorForEvents`, or Input Monitoring.
   - Clipboard monitoring must poll `NSPasteboard.general` (250 ms interval). Never use
     Accessibility APIs for reading the clipboard.
   - Auto-paste may use `CGEvent` for `Cmd+V`, but only after `AXIsProcessTrusted()`
     returns `true`. Never pass `kAXTrustedCheckOptionPrompt: true` and never show a
     system dialog. If Accessibility is unavailable, silently fall back to putting the
     item on the pasteboard and returning success.
   - The app must run as an accessory app: `LSUIElement = true` in `Info.plist` and
     `NSApp.setActivationPolicy(.accessory)` at startup.
3. **No external package dependencies.** Use Apple frameworks only (AppKit, SwiftUI,
   Carbon, CryptoKit, UniformTypeIdentifiers, QuartzCore).
4. **Build must stay green.** Every agent must verify with `SKIP_E2E=1 ./build.sh`
   before committing.
5. **Stay inside the assigned ownership area.** Do not rewrite another agent's files.
   Shared contracts (`Sources/Cippenheimer/Core`, `Sources/Cippenheimer/Models`) are frozen.
   Add extensions in your own area instead of changing public signatures.

## Directory ownership

| Area | Path | Owner |
| --- | --- | --- |
| App shell / wiring | `Sources/Cippenheimer/App`, `Sources/Cippenheimer/Core`, `Sources/Cippenheimer/Models`, `Sources/Cippenheimer/Support` | baseline (frozen) |
| Clipboard engine & persistence | `Sources/Cippenheimer/Storage` | `feat/storage` |
| Overlay drawer UI | `Sources/Cippenheimer/UI` | `feat/ui-drawer` |
| Menu bar, hotkey, direct paste | `Sources/Cippenheimer/System` | `feat/system-integration` |
| End-to-end test mode | `Sources/Cippenheimer/E2E` | `feat/e2e-tests` |

## Architecture

```
main.swift
  └── AppDelegate
        ├── ClipboardStore        (Storage)
        │     ├── NSPasteboard poller (250 ms)
        │     ├── capture pipeline (text, RTF, HTML, URL, image, file, color)
        │     ├── SHA-256 deduplication
        │     ├── pinboards
        │     └── JSON persistence in ~/Library/Application Support/Cippenheimer/
        ├── DrawerController      (UI)
        │     └── bottom NSPanel + NSVisualEffectView + horizontal cards
        ├── StatusItemController  (System)
        ├── HotkeyManager         (System, Carbon RegisterEventHotKey)
        ├── PasteService          (System, direct paste pipeline)
        └── E2ETestRunner         (E2E, --e2e-test only)

Supporting modules:
  StoreCipher + RetentionManager (Storage/EncryptionAndRetention.swift)
  ClipboardFilterEngine, TagStore, SmartFilterStore, filter bar, tag editor
  ThumbnailCache, MultiSelectionCoordinator, BulkActionBarView, drag helpers,
  AccessibilityConfigurator
  GlobalHotkeyRegistrar, HotkeyRecorderView, LaunchAtLoginManager, L10n
  CrashReporter
```

The baseline wires these components together so every branch is independently
buildable. Replace the stub implementation of your owned component; keep the
initializer signatures and public methods used by `AppDelegate` and the E2E runner.

## Frozen public contracts

### ClipboardItem / Pinboard

`Sources/Cippenheimer/Models/ClipboardItem.swift` defines:

- `ClipboardItemKind`: `text`, `richText`, `html`, `url`, `image`, `file`, `color`
- `ClipboardItem`: `id`, `kind`, `text`, `rtfData`, `html`, `urlString`, `urlTitle`,
  `faviconData`, `imagePNGData`, `filePaths`, `colorHex`, `sourceBundleID`,
  `sourceAppName`, `sourceColorHex`, `contentHash`, `createdAt`, `isPinned`,
  `pinboardIDs`, `byteSize`.
- Computed helpers: `previewText`, `displayTitle`, `isEmpty`.

`Sources/Cippenheimer/Models/Pinboard.swift` defines `Pinboard` with `id`, `name`,
`colorHex`, `createdAt`.

### ClipboardStore

```swift
init(storageDirectory: URL = ClipboardStore.defaultDirectory)
weak var delegate: ClipboardStoreDelegate?
private(set) var items: [ClipboardItem]
private(set) var pinboards: [Pinboard]
var isPaused: Bool
let storageDirectory: URL

func start()
func stop()
func reload()
func save()
@discardableResult func pollNow() -> ClipboardItem?
@discardableResult func capturePasteboard() -> ClipboardItem?
func noteOwnWrite(changeCount: Int)

func addPinboard(name: String, colorHex: String) -> Pinboard
func renamePinboard(id: UUID, to name: String)
func setPinboardColor(id: UUID, colorHex: String)
func deletePinboard(id: UUID)
func setPinned(_ pinned: Bool, itemID: UUID, pinboardID: UUID)
func isPinned(itemID: UUID, pinboardID: UUID) -> Bool
func items(in pinboardID: UUID?) -> [ClipboardItem]
func filteredItems(pinboardID: UUID?, query: String) -> [ClipboardItem]
func deleteItem(id: UUID)
func clearHistory(keepPinned: Bool)
func item(withID id: UUID) -> ClipboardItem?
```

### DrawerController

```swift
init(store: ClipboardStore)
var onSelect: ((ClipboardItem) -> Void)?
var onClose: (() -> Void)?
private(set) var isVisible: Bool
var frame: NSRect { get }
func show()
func hide()
func toggle()
func refresh()
```

The drawer must be an `NSPanel` with `.nonactivatingPanel` and `.floating`, anchored
to the bottom edge of `NSScreen.main` (fallback: `NSScreen.screens.first`).

### System components

```swift
final class HotkeyManager {
    var onHotkey: (() -> Void)?
    @discardableResult func register() -> Bool
    func unregister()
}
final class PasteService {
    @discardableResult func paste(item: ClipboardItem) -> Bool
    func copyToPasteboard(_ item: ClipboardItem)
}
final class StatusItemController {
    init(store: ClipboardStore, drawer: DrawerController, hotkeyManager: HotkeyManager)
    func install()
    func remove()
}
```

### E2E contract (`--e2e-test`)

`Cippenheimer --e2e-test` must run fully non-interactively, print machine-readable JSON
lines to stdout, and exit with `0` on success or `1` on failure. It must never require
a GUI interaction or a TCC permission prompt. Required coverage:

1. **Capture**: write plain text, URL, HEX/RGB color, and an image into
   `NSPasteboard.general`; verify each is captured with the correct kind, source app
   attribution, hash, and that re-writing identical content is deduplicated.
2. **Pinboards**: create a test pinboard, pin an item, verify search filtering, and
   verify persistence after constructing a fresh `ClipboardStore` on the same
   directory.
3. **Drawer**: show and hide the bottom drawer; verify it is visible and anchored to
   the bottom of `NSScreen.main`; verify opening latency is below 200 ms.
4. **Cleanup**: remove test items/pinboards, stop polling, restore the previous
   pasteboard contents, remove the isolated E2E storage directory, and restore the
   initial state. E2E uses an isolated store at
   `~/Library/Application Support/Cippenheimer/E2E` (wired in `AppDelegate`).

The runner may use a run-loop pump (`RunLoop.main.run(until:)`) to wait for the
250 ms poller. It must guard every wait with a timeout and report a JSON error on
failure before exiting `1`.

## Data & privacy

- Normal history is stored locally at
  `~/Library/Application Support/Cippenheimer/items.json` (encrypted index),
  `~/Library/Application Support/Cippenheimer/records/*.enc` (one encrypted record per
  item) and `~/Library/Application Support/Cippenheimer/pinboards.json`.
  If the history cannot be read, writes are blocked so the original is never overwritten.
- The app performs no network requests (no URL metadata or favicon fetches) and keeps
  thumbnails in memory only.
- Users can exclude applications by bundle identifier in Settings.
- `items.json`, `pinboards.json`, `tags.json` and `smart-filters.json` are
  encrypted with AES-GCM. The 256-bit master key lives in the macOS Keychain
  (service `io.github.cippenheimer.app.encryption`). Legacy plaintext files are migrated
  automatically before the store is opened.
- Retention can be set to daily, weekly, monthly, yearly or never. A background
  timer removes only unpinned items older than the chosen interval.
- The `--e2e-test` runner uses the isolated subdirectory `.../Cippenheimer/E2E` and
  removes it during cleanup.
- Pasteboard items whose type names contain `concealed`, `transient`, `sensitive`,
  `password`, `secret` or `autogenerated` are never captured.
- When “Ignore passwords and sensitive content” is enabled (default), entries copied
  from known password managers are skipped and previously persisted entries from those
  applications are purged from memory and disk.
- Settings provide pause/resume, the sensitive-content filter, history clearing,
  a Reveal button for the data folder, and the Accessibility/auto-paste status.
- Pinboards can be created with `+`, and renamed, recolored or deleted through the
  `…` actions button in the drawer or by right-clicking a pinboard tab.

## Tests and CI

- `swift test` runs the Swift Testing suite in `Tests/CippenheimerTests` (unit,
  UI/smoke and performance tests). XCTest is not required.
- `.github/workflows/ci.yml` builds, runs unit tests and attempts the
  non-interactive E2E suite with ad-hoc signing (`SIGN_IDENTITY=-`).
- `Resources/PrivacyInfo.xcprivacy` and `Resources/AppIcon.icns` are copied into
  the app bundle by `build.sh`; `Sources/Cippenheimer/Resources/*.lproj` provide
  German and English localization.
- Crash logs are written to
  `~/Library/Application Support/Cippenheimer/crashes/`.

## Build contract

`./build.sh`:

1. Builds the SwiftPM package (`swift build -c release`).
2. Packages `dist/Cippenheimer.app` (`Contents/MacOS/Cippenheimer`, `Contents/Info.plist`).
3. Signs with `codesign --force --deep --sign "${SIGN_IDENTITY:--}" dist/Cippenheimer.app`.
4. If `SKIP_E2E=1`, exits `0` immediately after signing.
5. Otherwise runs the bundled binary with `--e2e-test` under a 20-second watchdog
   and returns its exit code.

## UI reference

- Bottom overlay drawer, frosted glass, rounded top corners.
- Pinboard tabs at the top, live search, and a persisted grid/list layout toggle.
- Grid mode uses a horizontal card list with a colored header derived from the source
  app, a type badge, and a preview (text, image thumbnail, color circle, URL card).
- List mode uses compact vertical rows with a thumbnail, title, preview, source app,
  type, timestamp, and pin indicator.
- The `…` overflow menu offers pinboard rename/recolor/delete plus
  `Clear All History…`.
- Filter bar for content type, source app, date range, tags and saved smart
  filters.
- Multi-selection: `Cmd`-click toggles, `Shift`-click selects a range,
  `Cmd+A` selects all, `Cmd+C` copies, `Delete` removes the selection. A bulk
  action bar exposes copy, tag and delete.
- Cards and rows can be dragged into other macOS applications.
- Keyboard: Left/Right/Up/Down, `Cmd+1…9`, `Return` to paste, `Esc` to close or
  clear a selection, `Space` for a quick preview.
- Item context menu: copy, copy as plain text, tags and delete.

<!-- AI-HANDOFF:PROTOCOL -->
## AI handoff protocol

This repository is set up so another AI assistant can continue without the old chat.

- Before changing code, read `docs/REQUIREMENTS.md`, `docs/HANDOFF.md`, `docs/SESSIONS.md`
  and `docs/DECISIONS.md`. For UI/event bugs also read `docs/DEBUGGING.md` (reproduce
  with a real click first, verify at the failing layer, instrument instead of guessing).
- Whenever the user states a requirement or goal, record it in `docs/REQUIREMENTS.md`
  (dated, with status and verification evidence) and keep its current-state summary accurate.
- At the end of every session, update those files:
  - `docs/REQUIREMENTS.md`: new/changed requirements, status, open goals.
  - `docs/HANDOFF.md`: current objective, state, next steps, known issues.
  - `docs/SESSIONS.md`: a concise entry (asked / done / decisions / verified / next).
  - `docs/DECISIONS.md`: only durable architecture decisions.
- Run `node scripts/handoff.mjs update` after code or git-state changes.
- Run `node scripts/handoff.mjs pack` to create `docs/CONTEXT.md` for another AI.
- After every version bump: build + test green, commit, push (repo must stay PRIVATE),
  tag `vX.Y.Z` matching `CFBundleShortVersionString`, then refresh the private release
  with `./scripts/publish-release.sh` so tag, app, changelog and release always agree.
- Never put secrets, tokens, `.env` values, `data/` contents, or real user data in these files.
- Prefer verified facts over claims: record the exact command and result.
