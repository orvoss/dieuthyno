//
//  MediaSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct Media: View {
    @Default(.waitInterval) var waitInterval
    @Default(.mediaController) var mediaController
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Default(.hideNotchOption) var hideNotchOption
    @Default(.enableSneakPeek) private var enableSneakPeek
    @Default(.sneakPeekStyles) var sneakPeekStyles

    @Default(.enableLyrics) var enableLyrics

    var body: some View {
        Form {
            Section {
                Picker("Music Source", selection: $mediaController) {
                    ForEach(availableMediaControllers) { controller in
                        Text(controller.rawValue).tag(controller)
                    }
                }
                .onChange(of: mediaController) { _, _ in
                    NotificationCenter.default.post(
                        name: Notification.Name.mediaControllerChanged,
                        object: nil
                    )
                }
                if mediaController == .nowPlaying {
                    Defaults.Toggle(
                        "Prioritize Music Apps over Browsers",
                        key: .prioritizeMusicAppsOverBrowsers
                    )
                }
            } header: {
                SettingsSectionTitle("Media Source")
            } footer: {
                if MusicManager.shared.isNowPlayingDeprecated {
                    HStack {
                        Text("YouTube Music requires this third-party app to be installed: ")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        Link(
                            "https://github.com/pear-devs/pear-desktop",
                            destination: URL(string: "https://github.com/pear-devs/pear-desktop")!
                        )
                        .font(.caption)
                        .foregroundColor(.blue)  // Ensures it's visibly a link
                    }
                } else {
                    Text(
                        mediaController == .nowPlaying
                            ? "'Now Playing' works with all media apps. Prioritizing music apps keeps Spotify or Apple Music active when a browser video plays."
                            : "'Now Playing' was the only option on previous versions and works with all media apps."
                    )
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
            }

            Section {
                Toggle(
                    "Show Music Live Activity",
                    isOn: $coordinator.musicLiveActivityEnabled.animation()
                )
                Toggle("Show Sneak Peek on Playback Changes", isOn: $enableSneakPeek)
                Picker("Sneak Peek Style", selection: $sneakPeekStyles) {
                    ForEach(SneakPeekStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                HStack {
                    Stepper(value: $waitInterval, in: 0...10, step: 1) {
                        HStack {
                            Text("Media Inactivity Timeout")
                            Spacer()
                            Text("\(Defaults[.waitInterval], specifier: "%.0f") seconds")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Picker(
                    selection: $hideNotchOption,
                    label:
                        HStack {
                            Text("Full Screen Behavior")
                            customBadge(text: "Beta")
                        }
                ) {
                    Text("Hide for All Apps").tag(HideNotchOption.always)
                    Text("Hide for Media App Only").tag(
                        HideNotchOption.nowPlayingOnly)
                    Text("Never Hide").tag(HideNotchOption.never)
                }
            } header: {
                SettingsSectionTitle("Media Playback Live Activity")
            }

            Section {
                NotchShortcutRecorder("Toggle Sneak Peek", name: .toggleSneakPeek)
            } header: {
                SettingsSectionTitle("Keyboard Shortcut")
            }

            Section {
                MusicSlotConfigurationView()
                Defaults.Toggle(key: .enableLyrics) {
                    HStack {
                        Text("Show Lyrics Below Artist Name")
                        customBadge(text: "Beta")
                    }
                }
            } header: {
                SettingsSectionTitle("Media Controls")
            }  footer: {
                Text("Customize which controls appear in the music player. Volume expands when active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Media")
    }

    // Only show controller options that are available on this macOS version
    private var availableMediaControllers: [MediaControllerType] {
        if MusicManager.shared.isNowPlayingDeprecated {
            return MediaControllerType.allCases.filter { $0 != .nowPlaying }
        } else {
            return MediaControllerType.allCases
        }
    }
}
