import SwiftUI

/// Scroll target for a named section on a settings page, so search can jump straight to it.
public struct SettingsSectionAnchor: Hashable, Sendable {
    public let title: String

    public init(_ title: String) {
        self.title = title
    }
}

private struct HighlightedSettingsSectionKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

public extension EnvironmentValues {
    /// Title of the settings section search just jumped to, or `nil` when nothing is highlighted.
    var highlightedSettingsSection: String? {
        get { self[HighlightedSettingsSectionKey.self] }
        set { self[HighlightedSettingsSectionKey.self] = newValue }
    }
}

/// Section header that settings search can scroll to and highlight.
public struct SettingsSectionTitle: View {
    @Environment(\.highlightedSettingsSection) private var highlightedSection
    private let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        let isHighlighted = highlightedSection == title
        Text(title)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.accentColor.opacity(isHighlighted ? 0.35 : 0))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            }
            .id(SettingsSectionAnchor(title))
    }
}

/// `Section` with a title that settings search can jump to. Use it instead of `Section("Title")`
/// on settings pages.
public struct SettingsGroup<Content: View>: View {
    private let title: String
    private let content: Content

    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        Section {
            content
        } header: {
            SettingsSectionTitle(title)
        }
    }
}
