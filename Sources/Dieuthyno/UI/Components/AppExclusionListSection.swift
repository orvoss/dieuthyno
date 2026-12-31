import AppKit
import DieuthynoCore
import SwiftUI
import UniformTypeIdentifiers

/// Reusable Settings `Form` section for managing a list of app bundle identifiers (excluded or included apps),
/// featuring icon/name metadata caching, `NSOpenPanel` picker, running-app dropdown, and manual bundle ID entry.
public struct AppExclusionListSection: View {
    private struct AppMetadata {
        let displayName: String
        let icon: NSImage?
    }

    private struct RunningAppItem: Identifiable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    private let headerTitle: String
    private let emptyMessage: String
    private let footerText: String?
    private let choosePanelTitle: String
    private let choosePanelPrompt: String
    private let removeTooltip: String
    private let bundleIdentifiers: [String]
    private let onAdd: (String) -> Void
    private let onRemove: (String) -> Void

    @State private var manualBundleID: String = ""
    @State private var metadataCache: [String: AppMetadata] = [:]

    public init(
        headerTitle: String = "Excluded Applications",
        emptyMessage: String,
        footerText: String? = nil,
        choosePanelTitle: String = "Choose Application",
        choosePanelPrompt: String = "Exclude",
        removeTooltip: String = "Remove application",
        bundleIdentifiers: [String],
        onAdd: @escaping (String) -> Void,
        onRemove: @escaping (String) -> Void
    ) {
        self.headerTitle = headerTitle
        self.emptyMessage = emptyMessage
        self.footerText = footerText
        self.choosePanelTitle = choosePanelTitle
        self.choosePanelPrompt = choosePanelPrompt
        self.removeTooltip = removeTooltip
        self.bundleIdentifiers = bundleIdentifiers
        self.onAdd = onAdd
        self.onRemove = onRemove
    }

    public var body: some View {
        Section {
            if bundleIdentifiers.isEmpty {
                Text(emptyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(bundleIdentifiers, id: \.self) { bundleID in
                    let meta = metadataCache[bundleID]
                    HStack(spacing: 10) {
                        if let icon = meta?.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 20, height: 20)
                        } else {
                            Image(systemName: "app.dashed")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(meta?.displayName ?? bundleID)
                                .font(.body)
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button(role: .destructive) {
                            onRemove(bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(removeTooltip)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("Choose App…") {
                    chooseApplication()
                }
                .controlSize(.small)

                Menu("Running App") {
                    let apps = runningRegularApps()
                    if apps.isEmpty {
                        Text("No running apps available")
                    } else {
                        ForEach(apps) { item in
                            Button(item.name) {
                                onAdd(item.bundleID)
                            }
                            .disabled(bundleIdentifiers.contains {
                                $0.caseInsensitiveCompare(item.bundleID) == .orderedSame
                            })
                        }
                    }
                }
                .controlSize(.small)

                TextField("Or bundle ID (e.g. com.apple.Preview)", text: $manualBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManualBundleID()
                    }

                Button("Add") {
                    addManualBundleID()
                }
                .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .controlSize(.small)
            }
        } header: {
            SettingsSectionTitle(headerTitle)
        } footer: {
            if let footerText {
                Text(footerText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            refreshMetadataCache()
        }
        .onChange(of: bundleIdentifiers) { _, _ in
            refreshMetadataCache()
        }
    }

    private func addManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onAdd(trimmed)
        manualBundleID = ""
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.title = choosePanelTitle
        panel.prompt = choosePanelPrompt
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                onAdd(bundleID)
            }
        }
    }

    private func runningRegularApps() -> [RunningAppItem] {
        let selfBundleID = Bundle.main.bundleIdentifier
        var seen: Set<String> = []
        var items: [RunningAppItem] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != selfBundleID
            else {
                continue
            }
            let key = bundleID.lowercased()
            guard seen.insert(key).inserted else { continue }
            let name = app.localizedName?.isEmpty == false ? app.localizedName! : bundleID
            items.append(RunningAppItem(bundleID: bundleID, name: name))
        }

        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func refreshMetadataCache() {
        let activeIDs = Set(bundleIdentifiers)
        metadataCache = metadataCache.filter { activeIDs.contains($0.key) }

        for bundleID in bundleIdentifiers where metadataCache[bundleID] == nil {
            metadataCache[bundleID] = resolveMetadata(for: bundleID)
        }
    }

    private func resolveMetadata(for bundleID: String) -> AppMetadata {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let bundle = Bundle(url: appURL)
            let displayName =
                (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? FileManager.default.displayName(atPath: appURL.path)
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            return AppMetadata(displayName: displayName, icon: icon)
        }

        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame
        }) {
            return AppMetadata(
                displayName: running.localizedName ?? bundleID,
                icon: running.icon
            )
        }

        return AppMetadata(displayName: bundleID, icon: nil)
    }
}
