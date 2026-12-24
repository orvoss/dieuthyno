# dieuthyno

A lightweight, modular macOS menu bar utility hub.

**dieuthyno** keeps a single icon in your menu bar by default. Click it to reveal a floating utility bar with individual icons for each utility — click a utility icon to open its inline controls, or Option-click / right-click to toggle it on the spot. Every utility also has a **Show in Menu Bar** toggle (in its popover, its Settings page, tile right-click menu, and **Settings → General**) so you can show any individual utility directly in the macOS menu bar on its own.

Set an **Open Hub Shortcut** in **Settings → General** to open the hub from anywhere with search ready: type to filter, use the arrow keys to move, `Return` to open, and `Option-Return` for the alternate action (toggle by default).

## Included Utilities

### Notch
Full dynamic notch experience (formerly `boring.notch`) built natively into `dieuthyno`, with every setting exposed under **Settings → Notch** and live in-process integration with all other `dieuthyno` utilities.

- **Media & Visualizers:** Now Playing (`MediaRemoteAdapter`), Apple Music, Spotify, and YouTube Music controls, album-art tinting, spectrogram & custom Lottie visualizers, lyrics, sneak peek, and configurable playback buttons.
- **Notch Tabs:** Built-in **Shelf** (drag-and-drop staging + Quick Look + Quick Share), **Maccy** SQLite clipboard history, **AI Usage** (Claude/Codex/Gemini/CLIProxy live quotas), **omnia** Matrix messaging with unread badges and inline replies, **Proton Pass** vault search, **Calendar & Reminders**, and live **Camera Mirror**.
- **HUDs, Idle Animations & Live Activities:** Replacement volume, brightness, keyboard backlight, and mic HUDs, closed-notch battery alerts with integrated **Charge Limit** controls, **Notch Cat** / **Cool Face** idle animations, lock-screen SkyLight support, multi-display support, and closed-notch HUD toasts for `dieuthyno` hotkeys and events.
- **Seamless Migration:** Automatically imports saved preferences, keyboard shortcuts, and sessions from standalone `boring.notch` on first launch.

### Force Click → Middle Click
Maps Force Touch **Stage 2 Force Click** on a MacBook or Magic Trackpad to a native **middle click** (open links in a new tab, close browser tabs, etc.).

- Zero latency on normal left clicks and drags.
- Swallows Stage 2 pressure events so macOS Look Up / Quick Look does not pop up.
- Cancels the pending left-click on release so links do not also navigate the current tab.
- Configurable trigger timing (**On Force Click** vs **On Release**), drag tolerance, modifier key preservation (e.g. `Shift + Force Click`), optional extra haptic feedback, automatic pause during screenshot / screen-capture overlays, and per-app exclusions.
- Self-healing `CGEventTap` with automatic Accessibility permission detection.

### Mouse Fix
Enhances external third-party mice on macOS with smooth scrolling, trackpad-like gestures, button remapping, and pointer tuning.

- **Independent Reverse Scroll:** Flips vertical (and optional horizontal) mouse wheel scrolling while leaving your MacBook Trackpad / Magic Trackpad natural scrolling untouched.
- **Smooth Scrolling:** Display-synced (60Hz / 120Hz ProMotion) momentum scrolling with `Off`, `Regular`, `High`, and `Custom` smoothness presets, scroll speed, rapid-spin acceleration, and configurable modifier actions (`Shift` horizontal scroll, `Option` fast scroll, `Command` zoom, precision scroll).
- **Button Remapping & Click-and-Drag Gestures:** Remap Middle Button (Button 3), Side Buttons (Buttons 4 & 5), and Extra Buttons (6 & 7) across Single Click, Double Click, Click & Hold, and 4-way Click & Drag to Mission Control, App Exposé, Show Desktop, Launchpad, Switch Spaces, Back/Forward, Smart Zoom, Look Up, or custom keyboard shortcuts.
- **Click & Drag to Scroll:** Optionally hold a mouse button and drag to pan/scroll with smooth coasting momentum.
- **Pointer Sensitivity & Linear Tracking:** Customize mouse sensitivity and optionally disable macOS pointer acceleration (`Linear` mode), restoring your original system defaults automatically when disabled.
- **Per-Device & Per-App Awareness:** Automatically ignores continuous trackpad input, lists connected external mice via read-only IORegistry metadata (no Input Monitoring prompt), and supports per-app exclusions and global toggle shortcuts.

### Charge Limit
Caps MacBook battery charging at a customizable percentage (e.g. 80%) using macOS PowerUI or SMC backends with an optional one-click **Top Up to 100%** override.

### Speedtest
Measures your current download speed on demand with live throughput streaming, latency probe, configurable payload size (`10`–`100 MB`) and units (`Mbps` / `MB/s`), recent test history, global hotkey, and optional live menu bar speed readout when pinned.

### Quick Note
Summons a lightweight floating scratchpad with a global hotkey (`⌥⌘N` by default). Immediately takes keyboard focus so you can start typing with zero extra clicks, autosaves as you type, and automatically vanishes while saving whenever you press the hotkey again, hit `Escape`, or click outside.

### Maccy Clipboard
Connects with your existing **Maccy** installation (Mac App Store or direct download) so you can open Maccy's clipboard history right from `dieuthyno`, optionally auto-launch Maccy if stopped, click the tile or pinned icon to open Maccy directly, and consolidate your menu bar down to a single `dieuthyno` icon.

### Keep Awake
Prevents macOS display and/or system sleep using native IOKit power assertions (`IOPMAssertionCreateWithName`) with zero idle overhead.

- **One-click & timed sessions:** Keep awake indefinitely or for quick presets (`15m`, `30m`, `1h`, `3h`, or custom duration) with a live remaining countdown and `+15m` / `+1h` extensions.
- **Display vs. System sleep:** Keep both display and system awake, or allow the display to sleep while background tasks keep running.
- **Closed-lid mode:** Keep a MacBook running with the lid closed during a session, optionally only on the power adapter, with automatic release if the Mac gets hot. Needs one administrator approval for a sudoers rule limited to `pmset -a disablesleep 0` and `1`; normal lid sleep is restored when the session ends or `dieuthyno` quits.
- **Smart triggers:** Auto-pause when MacBook battery drops below a configurable threshold, or stay awake automatically while selected apps are running or the power adapter is connected. Optionally start a session at launch.
- **Menu bar readout:** Shows active status or remaining timer when pinned to the menu bar.

### Window Snap
Fast keyboard and pointer window management (Rectangle + EasyMove+Resize style) across single and multi-display setups.

- **Keyboard window snapping:** Customizable global shortcuts for halves, thirds, two-thirds, quarters, center, maximize, almost maximize, restore previous size, and moving windows across displays.
- **Drag-to-edge snapping:** Optional screen-edge and corner snapping with a translucent snap destination preview overlay.
- **Modifier move & resize anywhere:** Hold configurable modifiers (e.g. `⌃⌥` + left-drag to move, right-drag or `⇧` + left-drag to resize) anywhere inside a window without aiming for title bars or borders.
- **Gaps & exclusions:** Configurable window gaps, screen edge margins, and per-app exclusions.

### Audio & Mic Lock
Event-driven CoreAudio quick switcher and Bluetooth microphone hijack guard (zero polling, no extra permissions).

- **Quick output & input switcher:** Switch active audio output and input devices directly from the popover.
- **Prevent Bluetooth Mic Hijack:** Automatically keeps your preferred built-in or USB microphone active when AirPods or Bluetooth headsets connect so macOS never degrades output audio to low-bitrate SCO mono.
- **Global microphone mute & guards:** One-click or global hotkey microphone mute (with pinned menu bar status), plus optional auto-mute on system sleep or headphone disconnect.

### Display Control
Controls external monitor brightness, optional contrast, and speaker volume directly via hardware DDC/CI (`IOAVService` on Apple Silicon, `IOFramebuffer`/I2C on Intel) with smooth software dimming fallback.

- **Per-display sliders:** Adjust brightness, contrast, and monitor speaker volume/mute for every connected external monitor.
- **Native Mac media keys & OSD:** Map macOS brightness and volume keys (including `⌥⇧` fine steps) to the external display under the cursor or all external displays with a native-style translucent OSD.
- **Software dimming fallback & sync:** Automatically falls back to safe gamma dimming for non-DDC displays and optionally mirrors brightness changes from the built-in MacBook display.

### Quick System Toggles
Bundles everyday macOS tweaks and guards into one compact popover tile with zero idle overhead.

- **Hold `⌘Q` to Quit:** Optionally require holding `⌘Q` for a configurable duration (`0.3`–`2.5s`) with a floating progress HUD and per-app allow/deny lists to prevent accidental quits.
- **Finder & Appearance Switches:** One-click toggles for **Hide Desktop Icons**, **Show Hidden Files**, and **Dark Mode**.
- **Display & Session Actions:** Instant **Sleep Display** and **Lock Screen** actions, plus customizable popover visibility in Settings.

### Window Switcher
Per-window macOS switcher (`⌥Tab` by default) for switching directly between individual windows — including multiple windows per app, minimized windows, and hidden apps.

- **Keyboard-first HUD:** Cycle windows with your configured shortcut or arrow keys, and press `W` (close), `M` (minimize), `H` (hide app), or `Q` (quit app) directly from the switcher.
- **Flexible scoping:** Filter by **All Spaces**, **Current Space**, or **Active Display**, with MRU ordering and per-app exclusions.
- **Opt-in live previews:** Works out of the box with app icons and window titles using Accessibility permission; optionally enables ScreenCaptureKit window thumbnails when Screen Recording permission is granted.

### OCR & Color Picker
Offline screen text recognition and native color sampling directly to the clipboard.

- **Region OCR:** Trigger via popover or global hotkey to drag a selection across any display and copy recognized text offline using `ScreenCaptureKit` + Apple Vision (`VNRecognizeTextRequest`), with configurable line-break cleanup and lazy Screen Recording permission.
- **Native Color Eyedropper:** Zero-permission `NSColorSampler` with configurable output formats (`Hex`, `RGB`, `HSL`, `SwiftUI`, `CSS`), recent picked color history, and a subtle confirmation toast.

### Menu Bar Hider
Collapses third-party menu bar icons behind a draggable divider to keep your menu bar clean and avoid notch overflow.

- **Collapsible & Always-Hidden sections:** `⌘`-drag icons left of the divider to hide them, toggle with click, hover, or a global hotkey, and optionally enable a third **Always-Hidden** section for rarely used icons.
- **Auto-rehide & click-away dismissal:** Automatically re-hides expanded icons after a configurable delay (`2`–`60s`) or when clicking outside the menu bar.
- **Optional notch floating bar:** Optionally displays a translucent preview bar below the menu bar on notched MacBooks when Screen Recording permission is granted, while leaving `dieuthyno`'s own icons untouched.

### Power & Telemetry
Displays live hardware and battery metrics inside a `dieuthyno` popover tile and optionally in the menu bar when pinned.

- **Battery & power telemetry:** Live charge/discharge wattage, AC adapter wattage, battery temperature (`°C`/`°F`), cycle count, health percentage, and time remaining alongside **Charge Limit**.
- **System metrics:** Live CPU load, memory usage and macOS memory pressure level, and network upload/download throughput with rolling sparklines.
- **Low-energy sampling:** Automatically pauses high-frequency polling whenever the popover is closed and the utility is not pinned to the menu bar.

### Key Remaps
Lightweight macOS key remappings (Karabiner-lite) without a DriverKit system extension or background daemon.

- **One-click presets:** Caps Lock → Escape or Control, Caps Lock → Hyper Key (`⌃⌥⇧⌘`) with optional tap-for-Escape / hold-for-Hyper, Fn/Globe ↔ Control swap, and Right Command / Right Option quick remaps.
- **Custom HID mappings & keyboard targeting:** Map any standard HID usage key to another and scope remaps to all keyboards, built-in only, or external keyboards only.
- **Clean restore:** Snapshots and automatically restores original macOS `UserKeyMapping` tables whenever disabled, reset, or quit.

### File Shelf
A lightweight floating staging space for holding files, folders, images, URLs, and text snippets across windows, apps, and macOS Spaces.

- **Zero-friction triggers:** Shake to pop open a compact floating Dropover-style shelf right beside your cursor (with optional modifier-hold, screen-edge hover, global hotkey `⌥⌘F`, or menu bar toggle).
- **Native drag-and-drop & Quick Actions:** Compact frosted card with hero thumbnail / fanned multi-file stack, expandable item browser, Quick Look (`Space`), copy (`⌘C`), Share Sheet, Reveal in Finder, and automatic temporary-file cleanup.
- **Smart lifecycle:** Configurable auto-remove after drag-out, auto-hide when empty, expiration timers, persistence across restarts, and automatic temporary-file cleanup.

### Keyboard Clean Lock
Temporarily blocks all keyboard and media/function key input so you can clean your keyboard without triggering stray shortcuts.

- **Complete key suppression:** Self-healing `CGEventTap` swallows `keyDown`, `keyUp`, `flagsChanged`, and media/brightness/volume (`NX_SYSDEFINED`) keys while keeping the mouse active.
- **Floating HUD & failsafes:** Displays an unmistakable floating **Unlock Keyboard** HUD with optional auto-unlock countdown timer and automatic unlock on sleep, screen lock, or quit, plus optional built-in keyboard targeting.

### FotMob
Tracks a chosen football/soccer team's live match or latest completed result alongside their next scheduled fixture — in Notification Centre (WidgetKit) and the menu bar.

- **Notification Centre Widget (Small, Medium & Large):** Add the **FotMob** widget from Notification Centre (**Edit Widgets**) or Desktop to view live scores, last result with W/D/L badge, and next fixture countdown at a glance, with direct links to matches on FotMob and `dieuthyno` Settings.
- **Team search & live scores:** Search teams by name or paste a FotMob team ID/URL, view live score and match clock or last completed result with W/D/L badge, and see the next fixture in your local timezone with a live countdown.
- **Adaptive refresh & offline cache:** Polls every 30–60s during live matches, backs off between fixtures, caches the latest snapshot and club crests across restarts, and opens matches/teams directly on FotMob.

### Deskflow
Monitors and controls an existing **Deskflow** installation (keyboard & mouse sharing) directly from `dieuthyno`.

- **Role & status readout:** Detects `/Applications/Deskflow.app` and `deskflow-core`, parses `org.deskflow.deskflow.plist` and `Deskflow.conf` to display Server/Client role, screen layout or server address, port, and TLS status.
- **Quick controls & clean menu bar:** One-click Start / Stop / Restart (GUI app or headless `deskflow-core` mode), copy local hostname/IP for pairing, global toggle shortcut, `BoringNotchBridge` HUD events, and direct integration with **Menu Bar Hider**.
- **Trusted Wi-Fi auto-connect:** Event-driven (`CoreWLAN` + `NWPathMonitor` + wake notifications, zero polling) auto-start when joining configured Wi-Fi SSIDs (e.g., home network) and automatic quit after a configurable grace period off those networks (default 5 minutes), while respecting manual Start/Stop overrides.

### AirDrop
Controls macOS AirDrop discoverability and launches instant AirDrop transfers right from the menu bar.

- **One-click discoverability switching:** Toggle between **Receiving Off**, **Contacts Only**, and **Everyone** with prerequisite Wi-Fi / Bluetooth radio checks and optional global shortcut cycling.
- **Privacy auto-revert:** Automatically drops **Everyone** mode back to **Contacts Only** or **Off** after a configurable countdown (`5m`–`1h`, with `+10m` extend and instant revert controls) and optionally on system sleep.
- **Instant sharing:** Drag and drop files directly onto the popover, pick files/folders via global shortcut or button, or share your current clipboard (files, images, links, or text) through the native macOS AirDrop sheet.

### Bluetooth
Event-driven native macOS Bluetooth manager for radio power, paired devices, and accessory battery levels.

- **Power & device switching:** Toggle Bluetooth power (via popover, optional direct tile click, or global shortcut) and connect or disconnect any paired device in one click without blocking the UI.
- **Live accessory battery telemetry:** Surfaces single-device percentages (Magic Mouse, Magic Keyboard, Trackpad, headphones) via `IORegistry` and `IOBluetooth`, plus per-earbud and case levels (`L / R / Case`) for AirPods with configurable low-battery highlights.
- **Menu bar readout & zero idle polling:** Driven by `IOBluetooth` connect/disconnect and power notifications, with optional pinned menu bar icon, connected count, or pinned/lowest-battery readout.

### USB-C Cables
Live USB-C and MagSafe cable inspector for Apple Silicon Macs (inspired by [WhatCable](https://www.whatcable.uk/)) using read-only native `IOKit` and `AppleSMC` queries with zero helper daemons or extra permissions.

- **Live power metering & PD contracts:** Displays real-time wattage, voltage, and current (via SMC per-port / DC-in sensors with `AppleSmartBattery` fallback), rolling wattage sparkline, negotiated USB-PD contracts, and charger PDO profiles.
- **Cable e-marker & speed diagnostics:** Decodes USB-PD VDOs (`USB 2.0`, `USB 3.2 5/10 Gbps`, `USB4 / Thunderbolt 40/80 Gbps`, `60W / 100W / 240W EPR`, passive/active/optical construction, vendor identity, and USB-IF certification XID) alongside active USB 3, USB4/Thunderbolt, and DisplayPort links.
- **Plain-English bottleneck & fault detection:** Explains whether the cable, charger, or battery state is limiting charging or data speed, validates e-marker fields for spec anomalies, alerts on overcurrent or liquid detection faults, and includes an expandable **Technical Details** mode and one-click plain-text diagnostics export.
- **Battery menu bar readout:** When pinned, shows a native-style battery glyph with the charge percentage inside (bolt while charging); click it to open the full cable popover. Other readouts (watts, speed, port count) are in Settings.
- **Using Significant Energy:** Like the native battery menu, the popover lists apps averaging 1 W or more over the last 2 minutes (measured from per-process energy counters, with helper processes counted towards their app), plus Display Brightness when the built-in display is at 75% or brighter on battery.

## Updating

**dieuthyno** checks the rolling `latest` GitHub Release automatically and can update itself directly from the menu bar:

- Click the menu bar icon and open the `⋯` menu (or right-click the menu bar icon) → **Check for Updates…** / **Install Update**.
- When an update is available, an inline banner appears in the floating utility bar with a one-click **Update** button that verifies the SHA-256 checksum, replaces `dieuthyno.app`, and relaunches automatically.
- Automatic update checks can be toggled in **Settings → General → Updates**.

## Requirements

- macOS 14.0 (Sonoma) or later
- Force Touch trackpad with **Force Click and haptic feedback** enabled in **System Settings → Trackpad**
- **Accessibility** permission granted to `dieuthyno` in **System Settings → Privacy & Security → Accessibility**

## Building on macOS

Run the unit tests:

```bash
swift test
```

Build and package a universal `build/dieuthyno.app` (`arm64` + `x86_64`):

```bash
bash scripts/bundle-app.sh
```

Build an Apple Silicon-only binary (`arm64`):

```bash
ARCH=arm64 bash scripts/bundle-app.sh
```

Optional persistent code signing (preserves macOS Accessibility permission across in-app updates): set `DIEUTHYNO_CODESIGN_IDENTITY` locally, or configure `MACOS_CERT_P12` (base64 `.p12`) and `MACOS_CERT_PASSWORD` in GitHub Actions repository secrets.

Install into `/Applications`:

```bash
cp -R build/dieuthyno.app /Applications/
open /Applications/dieuthyno.app
```

## Architecture

- `Sources/DieuthynoCore/` — Pure Swift domain models and deterministic engines (unit-tested with `swift test`).
- `Sources/Dieuthyno/Core/` — `DieuthynoUtility` protocol and `UtilityRegistry`.
- `Sources/Dieuthyno/UI/MenuBar/` — Single `NSStatusItem` (`StatusBarController`), floating `UtilityBarPanel`, icon dock strip (`UtilityBarView`), and tile controls (`UtilityIconTileView`).
- `Sources/Dieuthyno/UI/Settings/` — Sidebar settings window automatically populated from registered utilities.
- `Sources/Dieuthyno/Utilities/` — Self-contained utility modules.

### Adding a New Utility

1. Create a folder under `Sources/Dieuthyno/Utilities/<UtilityName>/`.
2. Implement an `@Observable` class conforming to `DieuthynoUtility` (providing `descriptor`, `isEnabled`, `healthState`, lifecycle methods, `makePopoverView`, and `makeSettingsView`).
3. Register an instance inside `AppDelegate.registerUtilities()`.

It will automatically appear as a new icon in the revealed menu bar utility strip, in the status icon right-click menu, and in the Settings sidebar.
