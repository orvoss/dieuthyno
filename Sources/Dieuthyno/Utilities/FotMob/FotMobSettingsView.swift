import DieuthynoCore
import SwiftUI

public struct FotMobSettingsView: View {
    @Bindable var utility: FotMobUtility

    @State private var searchQuery: String = ""
    @State private var lastSubmittedQuery: String = ""
    @State private var directTeamInput: String = ""
    @State private var directInputError: String?
    @State private var didReloadWidgetRecently: Bool = false

    public init(utility: FotMobUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            selectedTeamSection
            findTeamSection
            widgetSection
            menuBarSection
            refreshSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Follow your favourite football club's live score, latest result, and next fixture in Notification Centre and the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Selected Team

    private var selectedTeamSection: some View {
        SettingsGroup("Selected Team") {
            if let teamID = utility.configuration.selectedTeamID {
                HStack(spacing: 10) {
                    FotMobCrestImage(
                        url: utility.selectedTeamCrestURL,
                        size: 26,
                        fallbackTint: .accentColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(utility.selectedTeamDisplayName ?? (utility.isLoading ? "Loading team…" : "Team #\(teamID)"))
                                .font(.subheadline.weight(.semibold))
                            if utility.isLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.7)
                            }
                        }
                        Text("FotMob ID: \(teamID)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Refresh") {
                        utility.refreshNow()
                    }
                    .controlSize(.small)
                    .disabled(!utility.isEnabled || utility.isLoading)

                    Button("Open in FotMob") {
                        utility.openTeamPage()
                    }
                    .controlSize(.small)

                    Button("Clear", role: .destructive) {
                        utility.clearSelectedTeam()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 2)

                if let error = utility.lastErrorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("No team selected yet. Search below, paste a FotMob team URL or ID, or pick a club from Popular Teams.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Find Team

    private var findTeamSection: some View {
        SettingsGroup("Choose a Team") {
            // 1. Search FotMob by name
            VStack(alignment: .leading, spacing: 8) {
                Text("Search by Team Name")
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 8) {
                    ZStack(alignment: .trailing) {
                        TextField("e.g. Liverpool, Arsenal, Real Madrid", text: $searchQuery)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                submitSearchNow()
                            }

                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                                lastSubmittedQuery = ""
                                utility.clearSearch()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 6)
                            .help("Clear search")
                        }
                    }

                    Button("Search") {
                        submitSearchNow()
                    }
                    .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || utility.isSearching)
                }
                .task(id: searchQuery) {
                    let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        lastSubmittedQuery = ""
                        utility.clearSearch()
                        return
                    }
                    guard trimmed.count >= 2, trimmed != lastSubmittedQuery else {
                        return
                    }
                    do {
                        try await Task.sleep(for: .milliseconds(350))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, trimmed != lastSubmittedQuery else { return }
                    lastSubmittedQuery = trimmed
                    utility.searchTeams(query: trimmed)
                }

                if utility.isSearching {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching FotMob…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let searchError = utility.searchErrorMessage {
                    Text(searchError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if !utility.searchResults.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(utility.searchResults.prefix(8)) { result in
                            teamOptionRow(result)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            // 2. Direct team ID or FotMob URL
            VStack(alignment: .leading, spacing: 6) {
                Text("Direct Team ID or FotMob URL")
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 8) {
                    TextField(
                        "8650 or https://www.fotmob.com/teams/8650/overview/liverpool",
                        text: $directTeamInput
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit {
                        applyDirectTeamInput()
                    }

                    Button("Use Team") {
                        applyDirectTeamInput()
                    }
                    .disabled(directTeamInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let directInputError {
                    Text(directInputError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("Paste any FotMob team page URL or numeric team ID.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // 3. Popular clubs quick-pick fallback
            DisclosureGroup("Popular Teams") {
                VStack(spacing: 4) {
                    ForEach(FotMobTeamSearchResult.popularTeams) { club in
                        teamOptionRow(club)
                    }
                }
                .padding(.top, 4)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private func teamOptionRow(_ team: FotMobTeamSearchResult) -> some View {
        let isSelected = utility.configuration.selectedTeamID == team.id
        return HStack(spacing: 9) {
            FotMobCrestImage(url: team.crestURL, size: 18, fallbackTint: .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(team.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                if let subtitle = team.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if isSelected {
                Label("Selected", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button("Select") {
                    utility.selectTeam(team)
                    directInputError = nil
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.green.opacity(0.09) : Color.primary.opacity(0.04))
        )
    }

    // MARK: - Notification Centre Widget

    private var widgetSection: some View {
        SettingsGroup("Notification Centre Widget") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("FotMob Widget (Small, Medium, Large)")
                        .font(.subheadline.weight(.medium))
                    Text("Click the date and time in the menu bar, choose Edit Widgets, then search for FotMob or dieuthyno.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(didReloadWidgetRecently ? "Reloaded" : "Reload Widget") {
                    utility.reloadNotificationCenterWidget()
                    didReloadWidgetRecently = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        didReloadWidgetRecently = false
                    }
                }
                .controlSize(.small)
            }
            .padding(.vertical, 2)

            if !utility.isWidgetExtensionBundled {
                Text("Widget extension is available when running the packaged dieuthyno.app bundle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name) {
            Text("Shows only your team's crest icon in the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Refresh Schedule

    private var refreshSection: some View {
        SettingsGroup("Refresh Schedule") {
            LabeledSliderRow(
                "Live Match Refresh",
                valueText: "\(utility.configuration.liveRefreshSeconds)s",
                value: liveRefreshBinding,
                in: Double(FotMobConfiguration.minLiveRefreshSeconds)...Double(FotMobConfiguration.maxLiveRefreshSeconds),
                step: 5
            )

            Picker("Between Matches", selection: $utility.configuration.idleRefreshMinutes) {
                ForEach(idleRefreshOptions, id: \.self) { minutes in
                    Text(formatMinutesOption(minutes)).tag(minutes)
                }
            }

            Text("Automatically adapts polling: fast during live matches, every 60s around kickoff, every 15m on match day, and paused while your Mac sleeps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Helpers

    private var liveRefreshBinding: Binding<Double> {
        Binding(
            get: { Double(utility.configuration.liveRefreshSeconds) },
            set: { utility.configuration.liveRefreshSeconds = Int($0.rounded()) }
        )
    }

    private var idleRefreshOptions: [Int] {
        var options = FotMobConfiguration.presetIdleRefreshMinutes
        let current = utility.configuration.idleRefreshMinutes
        if !options.contains(current) {
            options.append(current)
            options.sort()
        }
        return options
    }

    private func formatMinutesOption(_ minutes: Int) -> String {
        if minutes >= 60 && minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "Every 1 hour" : "Every \(hours) hours"
        }
        return "Every \(minutes) min"
    }

    private func submitSearchNow() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastSubmittedQuery = ""
            utility.clearSearch()
            return
        }
        lastSubmittedQuery = trimmed
        utility.searchTeams(query: trimmed)
    }

    private func applyDirectTeamInput() {
        if utility.selectTeam(fromInput: directTeamInput) {
            directInputError = nil
            directTeamInput = ""
        } else {
            directInputError = "Enter a positive numeric team ID or a valid FotMob team URL."
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.snapshot?.isLive == true ? .green : .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
