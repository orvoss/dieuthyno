import Foundation

/// Settings page a search result opens. Notch tabs are identified by their raw value because the
/// tab type lives in the Notch module.
public enum SettingsSearchPage: Hashable, Sendable {
    case general
    case utilitiesOverview
    case utility(String)
    case notch(String)
}

/// One setting that can be found from the Settings search field.
public struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    public let page: SettingsSearchPage
    /// Title of the section the setting sits in, matching its `SettingsSectionTitle`. `nil` when the
    /// setting sits above the page's first titled section or is repeated on many pages.
    public let section: String?
    public let title: String
    public let keywords: [String]

    public var id: Self { self }

    public init(page: SettingsSearchPage, section: String?, title: String, keywords: [String]) {
        self.page = page
        self.section = section
        self.title = title
        self.keywords = keywords
    }
}

/// Every searchable setting. `SettingsSearchIndexTests` checks each title and section against the
/// page's source, so renaming a setting without updating this list fails the tests.
public enum SettingsSearchIndex {
    /// Finds settings where every word of `query` matches. A page name alone isn't enough, since the
    /// page itself is already listed; it only narrows words that match the setting ("mouse speed").
    /// Results whose title starts with the query come first, then other title matches, then the rest.
    public static func search(
        _ query: String,
        in entries: [SettingsSearchEntry] = SettingsSearchIndex.entries,
        pageName: (SettingsSearchPage) -> String
    ) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        var ranked: [[SettingsSearchEntry]] = [[], [], []]
        for entry in entries {
            let ownText = ([entry.title, entry.section ?? ""] + entry.keywords).joined(separator: "\n")
            guard words.contains(where: { ownText.localizedStandardContains($0) }) else { continue }
            let allText = ownText + "\n" + pageName(entry.page)
            guard words.allSatisfy({ allText.localizedStandardContains($0) }) else { continue }

            if entry.title.lowercased().hasPrefix(trimmed.lowercased()) {
                ranked[0].append(entry)
            } else if words.allSatisfy({ entry.title.localizedStandardContains($0) }) {
                ranked[1].append(entry)
            } else {
                ranked[2].append(entry)
            }
        }
        return ranked.flatMap { $0 }
    }

    private static let shortcutKeywords = ["shortcut", "hotkey", "keybind", "keyboard"]

    private struct Group {
        let section: String?
        let titles: [String]
        let keywords: [String]

        init(_ section: String?, _ titles: [String], isShortcut: Bool = false, keywords: [String] = []) {
            self.section = section
            self.titles = titles
            self.keywords = isShortcut ? SettingsSearchIndex.shortcutKeywords + keywords : keywords
        }
    }

    public static let entries: [SettingsSearchEntry] = {
        var entries: [SettingsSearchEntry] = []
        func add(_ page: SettingsSearchPage, _ groups: [Group]) {
            for group in groups {
                for title in group.titles {
                    entries.append(
                        SettingsSearchEntry(
                            page: page,
                            section: group.section,
                            title: title,
                            keywords: group.keywords
                        )
                    )
                }
            }
        }

        add(.general, [
            Group("Startup", [
                "Launch at Login"
            ], keywords: ["start", "boot", "open automatically"]),
            Group("Menu Bar Hub", [
                "Menu Bar Icon",
                "Utility Icon Click",
                "Close Utility Bar After Quick Toggle"
            ], keywords: ["dropdown", "tile"]),
            Group("Notch", [
                "Hide Menu Bar Icon While Notch Is Active"
            ]),
            Group("Updates", [
                "Automatically Check for Updates"
            ], keywords: ["version", "release", "upgrade"]),
            Group("About", [
                "Version",
                "Build Commit"
            ])
        ])
        add(.utilitiesOverview, [
            Group(nil, [
                "Show in Menu Bar",
                "Show in Dropdown"
            ], keywords: ["pin", "hide", "visible"])
        ])
        add(.utility("airdrop"), [
            Group("Privacy & Auto-Revert", [
                "Automatically Revert From Everyone",
                "Revert After",
                "Revert To",
                "Revert From Everyone on Sleep"
            ], keywords: ["discoverable", "visibility"]),
            Group("Global Shortcuts", [
                "Cycle Discoverability Mode",
                "Send Files via AirDrop…"
            ], isShortcut: true)
        ])
        add(.utility("audio-control"), [
            Group("Bluetooth Mic Hijack Prevention", [
                "Prevent Bluetooth Headsets From Taking Over Microphone",
                "Preferred Microphone",
                "Always Keep Preferred Microphone When Connected"
            ], keywords: ["mic", "input", "airpods"]),
            Group("Global Microphone Mute", [
                "Toggle Microphone Mute"
            ], isShortcut: true, keywords: ["mic"]),
            Group("Auto-Mute Guards", [
                "Mute Output When Headphones Disconnect",
                "Mute Output on System Sleep"
            ], keywords: ["sound", "speakers", "volume"])
        ])
        add(.utility("battery-charge-limit"), [
            Group("Global Shortcut", [
                "Toggle Charge Limit"
            ], isShortcut: true),
            Group("Charge Limit", [
                "Maximum Charge Level",
                "Resume Charging Hysteresis",
                "Restore Normal Charging When dieuthyno Quits"
            ], keywords: ["battery", "80%"]),
            Group("Hardware Control Helper", [
                "SMC Helper Status"
            ], keywords: ["install"])
        ])
        add(.utility("bluetooth"), [
            Group("Behavior", [
                "Low Battery Warning",
                "Show Disconnected Paired Devices",
                "Click Tile Toggles Bluetooth Power Directly",
                "Pinned Battery Device"
            ], keywords: ["headphones", "airpods"]),
            Group("Global Shortcut", [
                "Toggle Bluetooth Power"
            ], isShortcut: true)
        ])
        add(.utility("deskflow"), [
            Group("Controls & Menu Bar", [
                "Launch Mode",
                "Pinned Menu Bar Label"
            ]),
            Group("Controls & Menu Bar", [
                "Toggle Sharing Shortcut"
            ], isShortcut: true),
            Group("Network Auto-Connect", [
                "Auto-Start on Trusted Wi-Fi",
                "Trusted Wi-Fi Networks"
            ], keywords: ["ssid", "location"]),
            Group("Optional Overrides", [
                "Role Override"
            ], keywords: ["server", "client"]),
            Group("Pairing Info", [
                "Primary LAN IP",
                "Local Hostname"
            ], keywords: ["address"])
        ])
        add(.utility("display-control"), [
            Group("Native Mac Media Keys", [
                "Control External Brightness With Brightness Keys",
                "Control External Monitor Speakers With Volume Keys",
                "Target Displays",
                "Show On-Screen Display (OSD) Feedback"
            ], keywords: ["monitor", "screen"]),
            Group("Controls & Synchronization", [
                "Software Dimming Fallback",
                "Show Contrast Slider in Popover",
                "Sync External Brightness With Built-in MacBook Display"
            ], keywords: ["monitor", "screen", "ddc"])
        ])
        add(.utility("file-shelf"), [
            Group("Global Shortcut", [
                "Toggle File Shelf"
            ], isShortcut: true),
            Group("Auto-Reveal During Drag", [
                "Shake Pointer to Reveal",
                "Hold Modifier Key During Drag",
                "Reveal Modifier",
                "Screen-Edge Hover",
                "Edge Trigger Zone"
            ]),
            Group("Quick Send", [
                "Show Quick Send Button"
            ], keywords: ["share"]),
            Group("Placement & Appearance", [
                "Shelf Position",
                "Shelf Size",
                "Multi-Display Placement",
                "Click Tile Toggles Shelf Directly"
            ]),
            Group("Staging & Lifecycle", [
                "Group Multi-File Drops into Stack",
                "Remove Items After Dragging Out",
                "Auto-Hide Shelf When Empty",
                "Auto-Expire Staged Items",
                "Persist Staged Items Across Restarts"
            ])
        ])
        add(.utility("force-click-middle-click"), [
            Group("Behavior", [
                "Trigger Timing",
                "Cancel Pending Left-Click",
                "Preserve Modifier Keys",
                "Pause During Screen Capture",
                "Extra Haptic Feedback",
                "Drag Tolerance"
            ], keywords: ["trackpad", "middle click"]),
            Group("Shortcut", [
                "Global Toggle Shortcut"
            ], isShortcut: true)
        ])
        add(.utility("fotmob"), [
            Group("Choose a Team", [
                "Search by Team Name",
                "Direct Team ID or FotMob URL"
            ], keywords: ["football", "soccer", "club"]),
            Group("Notification Centre Widget", [
                "FotMob Widget (Small, Medium, Large)"
            ], keywords: ["center"]),
            Group("Refresh Schedule", [
                "Live Match Refresh",
                "Between Matches"
            ], keywords: ["interval"])
        ])
        add(.utility("keep-awake"), [
            Group("Global Shortcut", [
                "Toggle Keep Awake"
            ], isShortcut: true),
            Group("Session", [
                "Sleep Prevention",
                "Default Quick-Toggle Duration",
                "Start a Session When dieuthyno Launches"
            ], keywords: ["caffeine", "timer"]),
            Group("Closed Lid", [
                "Keep Running With Lid Closed",
                "Only on Power Adapter",
                "Allow Sleep if the Mac Gets Hot",
                "Password After Display Turns Off"
            ], keywords: ["clamshell", "sleep"]),
            Group("Smart Triggers", [
                "Pause Automatically on Low Battery",
                "Battery Threshold",
                "Keep Awake While on Power Adapter",
                "Keep Awake While Selected Apps Are Running"
            ], keywords: ["sleep"])
        ])
        add(.utility("keyboard-lock"), [
            Group("Global Shortcut", [
                "Toggle Keyboard Clean Lock"
            ], isShortcut: true),
            Group("Cleaning Behavior", [
                "Keyboard Scope",
                "Auto-Unlock Timer"
            ]),
            Group("Locked State Banner", [
                "Show Floating Unlock Banner While Locked",
                "Show Blocked Keystroke Counter",
                "Show Hardware Power / Touch ID Note"
            ])
        ])
        add(.utility("key-remaps"), [
            Group("Global Shortcut", [
                "Toggle Key Remaps"
            ], isShortcut: true),
            Group("Caps Lock & Hyper Key", [
                "Caps Lock Mode",
                "Tap for Escape, Hold for Hyper (⌃⌥⇧⌘)",
                "Tap Threshold"
            ]),
            Group("Modifier Quick Presets", [
                "Swap Fn / Globe and Left Control",
                "Right Command (Right ⌘)",
                "Right Option (Right ⌥)"
            ]),
            Group("Keyboard Targeting", [
                "Apply Remaps To"
            ]),
            Group("Custom 1-to-1 HID Key Mappings", [
                "Add Mapping"
            ], keywords: ["rebind", "custom key"])
        ])
        add(.utility("maccy-clipboard"), [
            Group("Notch Clipboard", [
                "Show Clipboard History in Notch"
            ]),
            Group("Triggering", [
                "Maccy Shortcut",
                "Custom Popup Shortcut",
                "Additional dieuthyno Shortcut"
            ], isShortcut: true, keywords: ["clipboard"]),
            Group("Triggering", [
                "Launch Maccy If Not Running",
                "Open Maccy Directly on Click"
            ]),
            Group("Menu Bar", [
                "Hide Maccy's Menu Bar Icon",
                "Pause Clipboard Capture"
            ], keywords: ["clipboard"])
        ])
        add(.utility("menu-bar-hider"), [
            Group("Global Shortcut", [
                "Toggle Hidden Icons"
            ], isShortcut: true, keywords: ["chevron", "show", "hide", "open", "close"]),
            Group("Sections", [
                "Always-Hidden Section",
                "Separator Style"
            ], keywords: ["divider", "chevron", "icon"]),
            Group("Behavior", [
                "Auto-Rehide Expanded Icons",
                "Auto-Rehide Delay",
                "Re-hide on Click Outside",
                "Expand on Hover"
            ], keywords: ["collapse", "hide"]),
            Group("Notch Floating Bar", [
                "Show Floating Bar Below Notch"
            ]),
            Group("macOS Protection Override Indicator", [
                "Hide Protection Override Menu Bar Icon"
            ], keywords: ["privacy", "shield"])
        ])
        add(.utility("mouse-fix"), [
            Group("Shortcut", [
                "Global Toggle Shortcut"
            ], isShortcut: true),
            Group("Scrolling", [
                "Reverse Vertical Scroll Direction",
                "Reverse Horizontal Scroll Direction",
                "Only Affect External Mice",
                "Smoothness",
                "Smoothness Duration",
                "Scroll Speed",
                "Rapid-Spin Acceleration",
                "Shift + Scroll",
                "Option + Scroll",
                "Command + Scroll",
                "Control + Scroll"
            ], keywords: ["wheel", "natural"]),
            Group("Buttons & Click-and-Drag Gestures", [
                "Enable Button Remapping & Click-and-Drag Gestures",
                "Click & Drag to Scroll Button",
                "Drag-to-Scroll Speed",
                "Invert Drag-to-Scroll Direction",
                "Drag Gesture Threshold",
                "Click & Hold Duration",
                "Double-Click Window"
            ]),
            Group("Pointer Speed & Acceleration", [
                "Pointer Curve",
                "Disable Pointer Acceleration (Linear)",
                "Pointer Sensitivity"
            ], keywords: ["cursor", "tracking"])
        ])
        add(.utility("quick-note"), [
            Group("Global Shortcut", [
                "Open Quick Note"
            ], isShortcut: true),
            Group("Behavior", [
                "Dismiss on Focus Loss",
                "Dismiss on Escape",
                "Click Tile Opens Note Directly"
            ]),
            Group("Appearance", [
                "Font Size",
                "Use Monospace Font",
                "Placement",
                "Panel Size"
            ]),
            Group("Storage", [
                "Note File"
            ], keywords: ["folder", "location", "save"])
        ])
        add(.utility("quick-system-toggles"), [
            Group("Hold ⌘Q to Quit", [
                "Require Holding ⌘Q Before Quitting Apps",
                "Hold Duration",
                "App Filter"
            ], keywords: ["command q"]),
            Group("Popover Visibility", [
                "Popover Visibility"
            ], keywords: ["show", "hide"]),
            Group("Quick Actions", [
                "Hide Desktop Icons",
                "Show Hidden Files in Finder",
                "Dark Mode"
            ], keywords: ["appearance", "theme"])
        ])
        add(.utility("screen-capture-tools"), [
            Group("Global Shortcuts", [
                "Capture Text (OCR)",
                "Pick Color"
            ], isShortcut: true, keywords: ["colour", "eyedropper"]),
            Group("OCR Options", [
                "Line Break Handling",
                "Use Language Correction",
                "Trim Leading & Trailing Whitespace",
                "Collapse Extra Spaces",
                "Screen Recording Permission"
            ], keywords: ["text recognition"]),
            Group("Color Picker Options", [
                "Default Output Format",
                "Recent Swatches"
            ], keywords: ["hex", "rgb", "colour"]),
            Group("Feedback", [
                "Show Confirmation Toast"
            ], keywords: ["notification"])
        ])
        add(.utility("speedtest"), [
            Group("Test", [
                "Speed Unit",
                "Test Payload Size",
                "Measure Latency"
            ], keywords: ["internet", "ping"]),
            Group("Global Shortcut", [
                "Run Speedtest"
            ], isShortcut: true),
            Group("Custom Server", [
                "Custom Test URL"
            ], keywords: ["endpoint"]),
            Group("History", [
                "Recent Results"
            ])
        ])
        add(.utility("system-telemetry"), [
            Group("Sampling", [
                "Refresh Interval"
            ]),
            Group("Display & History", [
                "Temperature Unit",
                "Show Sparkline Charts",
                "History Window"
            ], keywords: ["celsius", "fahrenheit", "graph"])
        ])
        add(.utility("tailscale"), [
            Group("Global Shortcut", [
                "Toggle Tailscale Connection"
            ], isShortcut: true, keywords: ["vpn"]),
            Group("Behavior", [
                "Allow Local Network Access on Exit Node",
                "Show Offline Devices by Default",
                "Click Tile Toggles Connection Directly",
                "Refresh Interval"
            ], keywords: ["vpn", "lan"]),
            Group("Installation & CLI", [
                "Custom CLI Path Override"
            ])
        ])
        add(.utility("usb-cable"), [
            Group("Popover & Refresh", [
                "Live Refresh Interval",
                "Hide Empty Ports",
                "Show Live Power Sparkline",
                "Always Show Technical Details (Engineer Mode)"
            ]),
            Group("Diagnostics & Fault Alerts", [
                "Alert on Mid-Session Port Faults"
            ], keywords: ["notification"])
        ])
        add(.utility("window-snap"), [
            Group("Keyboard Shortcuts", [
                "Keyboard Shortcuts"
            ], isShortcut: true, keywords: ["left half", "right half", "maximize", "tile", "thirds"]),
            Group("Modifier Move & Resize (EasyMove+Resize)", [
                "Move Windows by Holding Modifiers + Left-Drag",
                "Resize Windows Anywhere Inside Frame",
                "Modifier Keys",
                "Resize Trigger"
            ]),
            Group("Drag-to-Edge Snapping", [
                "Snap Windows When Dragged to Screen Edges & Corners",
                "Edge Sensitivity",
                "Show Translucent Snap Preview Overlay"
            ]),
            Group("Window Padding & Gaps", [
                "Gap Between Windows",
                "Screen Edge Margin"
            ])
        ])
        add(.utility("window-switcher"), [
            Group("Activation Shortcut", [
                "Cycle Windows"
            ], isShortcut: true, keywords: ["alt tab"]),
            Group("Window Filtering", [
                "Scope",
                "Include Minimized Windows",
                "Include Hidden Apps"
            ]),
            Group("Window Previews", [
                "Show Live Window Thumbnails",
                "Screen Recording Permission"
            ])
        ])
        add(.notch("general"), [
            Group("Displays", [
                "Show on All Displays",
                "Preferred Display",
                "Automatically Switch Displays"
            ], keywords: ["monitor", "screen"]),
            Group("Notch Sizing", [
                "Notch Height on Notch Displays",
                "Notch Height on Non-Notch Displays"
            ], keywords: ["size"]),
            Group("Notch Behavior", [
                "Toggle Notch Open"
            ], isShortcut: true),
            Group("Notch Behavior", [
                "Open Notch on Hover",
                "Enable Haptic Feedback",
                "Remember Last Tab",
                "Hover Delay"
            ]),
            Group("Minimised Notch", [
                "Default View When Minimised",
                "Show Music Live Activity While Playing",
                "Cat Style"
            ], keywords: ["minimized", "closed notch"]),
            Group("Gesture Control", [
                "Enable Gestures",
                "Close Gesture",
                "Gesture Sensitivity"
            ], keywords: ["swipe"]),
            Group("Notch Hub", [
                "Show Utility Popover in Open Notch Header",
                "Show HUD Toasts in Closed Notch"
            ])
        ])
        add(.notch("appearance"), [
            Group("General", [
                "Always Show Tabs",
                "Show Settings Icon in Notch"
            ]),
            Group("Media", [
                "Colored Spectrogram",
                "Player Tinting",
                "Enable Blur Effect Behind Album Art",
                "Slider Color"
            ], keywords: ["music", "colour"]),
            Group("Additional Features", [
                "Enable Mirror",
                "Mirror Shape",
                "Idle Animation While Inactive"
            ], keywords: ["camera", "face", "cat"])
        ])
        add(.notch("media"), [
            Group("Media Source", [
                "Music Source",
                "Prioritize Music Apps over Browsers"
            ], keywords: ["spotify", "apple music", "youtube"]),
            Group("Media Playback Live Activity", [
                "Show Music Live Activity",
                "Show Sneak Peek on Playback Changes",
                "Sneak Peek Style",
                "Media Inactivity Timeout",
                "Full Screen Behavior"
            ], keywords: ["fullscreen"]),
            Group("Keyboard Shortcut", [
                "Toggle Sneak Peek"
            ], isShortcut: true),
            Group("Media Controls", [
                "Show Lyrics Below Artist Name"
            ], keywords: ["buttons"])
        ])
        add(.notch("calendar"), [
            Group("Keyboard Shortcut", [
                "Open Calendar"
            ], isShortcut: true),
            Group(nil, [
                "Show Calendar",
                "Hide Completed Reminders",
                "Hide All-Day Events",
                "Auto-Scroll to Next Event",
                "Always Show Full Event Titles"
            ])
        ])
        add(.notch("hud"), [
            Group("General", [
                "Replace System HUD",
                "Option Key Behaviour",
                "Progress Bar Style",
                "Enable Glowing Effect",
                "Tint Progress Bar with Accent Color"
            ], keywords: ["volume", "brightness", "behavior"]),
            Group("Open Notch", [
                "Show HUD in Open Notch"
            ]),
            Group("Closed Notch", [
                "HUD Style",
                "Show Percentage"
            ])
        ])
        add(.notch("battery"), [
            Group("General", [
                "Show Battery Indicator",
                "Show Power Status Notifications"
            ]),
            Group("Battery Information", [
                "Show Battery Percentage",
                "Show Power Status Icons"
            ]),
            Group("Charge Limit", [
                "Show Charge Limit Controls"
            ])
        ])
        add(.notch("shelf"), [
            Group("General", [
                "Enable Shelf",
                "Open Shelf by Default if Items Are Present",
                "Expanded Drag Detection Area",
                "Copy Items on Drag",
                "Remove from Shelf After Dragging"
            ], keywords: ["files", "drop"]),
            Group("Quick Share", [
                "Quick Share Service"
            ], keywords: ["airdrop"])
        ])
        add(.notch("clipboard"), [
            Group("General", [
                "Show Clipboard Tab in Notch",
                "Close Notch After Copying an Item",
                "Paste Automatically After Copying (Requires Accessibility)",
                "History Items to Load"
            ]),
            Group("Maccy Database", [
                "Database Path"
            ]),
            Group("Keyboard Shortcut", [
                "Open Clipboard"
            ], isShortcut: true)
        ])
        add(.notch("aiUsage"), [
            Group("CLIProxy (Antigravity & Claude)", [
                "Enable CLIProxy",
                "Show All Antigravity Model Groups (Include Non-Gemini)"
            ], keywords: ["api", "key"]),
            Group("Display", [
                "Enable AI Usage Tab",
                "Show Usage Readout When Notch Is Closed",
                "Closed-Notch Layout",
                "Closed-Notch Provider",
                "Only Show on Closed Notch When",
                "Show Remaining Quota Instead of Used",
                "Refresh Interval"
            ], keywords: ["quota", "limit"]),
            Group("CodexBar (Optional)", [
                "Auto-Detect Local CodexBar CLI"
            ]),
            Group("Keyboard Shortcut", [
                "Open AI Usage"
            ], isShortcut: true)
        ])
        add(.notch("omnia"), [
            Group("Account", [
                "Enable omnia Tab",
                "Homeserver",
                "Sign-In Method"
            ], keywords: ["matrix", "login"]),
            Group("Inbox", [
                "Default Filter",
                "Mark Read on Reply",
                "Mark Read on Copy Code"
            ], keywords: ["messages", "chat"]),
            Group("Closed Notch", [
                "Closed-Notch Display",
                "Incoming Message Sneak Peeks",
                "Hide Message Preview Text",
                "Verification Code Auto-Banner",
                "Incoming Call Alerts"
            ], keywords: ["notification", "otp"]),
            Group("Keyboard Shortcut", [
                "Open omnia in Notch"
            ], isShortcut: true)
        ])
        add(.notch("protonPass"), [
            Group("Proton Pass", [
                "Enable Proton Pass Tab",
                "Session Status"
            ], keywords: ["login", "password"]),
            Group(nil, [
                "Cache Vault List Offline for Instant Loading"
            ]),
            Group("Behavior & Security", [
                "Require Touch ID / Biometrics on Unlock",
                "Suggest Logins Matching Active Browser Tab Domain",
                "Stay Open After Copying",
                "Auto-Clear Copied Secrets"
            ], keywords: ["password"]),
            Group("Keyboard Shortcut", [
                "Open Proton Pass"
            ], isShortcut: true)
        ])
        add(.notch("advanced"), [
            Group("Accent Color", [
                "Accent Color"
            ], keywords: ["colour", "tint", "theme"]),
            Group("Window Appearance", [
                "Enable Window Shadow",
                "Corner Radius Scaling"
            ]),
            Group("Window Behavior", [
                "Extend Hover Area",
                "Hide Title Bar",
                "Show Notch on Lock Screen",
                "Hide from Screen Recording"
            ]),
            Group("Upstream Notch Sync", [
                "Check for Upstream Updates"
            ])
        ])
        return entries
    }()
}
