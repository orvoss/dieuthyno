import SwiftUI

/// Reusable Settings `Form` toggle that shows or hides an individual utility directly in the macOS menu bar.
public struct UtilityMenuBarPinToggle: View {
    let utilityID: String
    let utilityName: String?

    @Environment(AppPreferences.self) private var preferences: AppPreferences?

    public init(utilityID: String, utilityName: String? = nil) {
        self.utilityID = utilityID
        self.utilityName = utilityName
    }

    public var body: some View {
        if let preferences {
            Toggle(
                isOn: Binding(
                    get: { preferences.isUtilityEffectivelyPinned(utilityID) },
                    set: { preferences.setUtilityPinned($0, id: utilityID) }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show in Menu Bar")
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var subtitleText: String {
        if let utilityName {
            return "Displays \(utilityName) as its own icon directly in the macOS menu bar."
        }
        return "Displays this utility as its own icon directly in the macOS menu bar."
    }
}

/// Unified `Section("Menu Bar")` for utility settings views. Utilities with extra menu bar display
/// options pass them via the optional trailing `extraContent` builder instead of adding a second section.
public struct UtilityMenuBarPinSection<ExtraContent: View>: View {
    let utilityID: String
    let utilityName: String?
    let extraContent: ExtraContent

    public init(
        utilityID: String,
        utilityName: String? = nil,
        @ViewBuilder extraContent: () -> ExtraContent
    ) {
        self.utilityID = utilityID
        self.utilityName = utilityName
        self.extraContent = extraContent()
    }

    public var body: some View {
        Section("Menu Bar") {
            UtilityMenuBarPinToggle(utilityID: utilityID, utilityName: utilityName)
            extraContent
        }
    }
}

public extension UtilityMenuBarPinSection where ExtraContent == EmptyView {
    init(utilityID: String, utilityName: String? = nil) {
        self.init(utilityID: utilityID, utilityName: utilityName) {
            EmptyView()
        }
    }
}
