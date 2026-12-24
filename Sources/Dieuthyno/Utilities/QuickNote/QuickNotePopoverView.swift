import AppKit
import DieuthynoCore
import SwiftUI

@MainActor
public struct QuickNotePopoverView: View {
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    @Bindable var utility: QuickNoteUtility
    let openSettings: () -> Void

    public init(utility: QuickNoteUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            headerAccessory: {
                if let shortcut = utility.configuration.toggleShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(DieuthynoSurface.elevatedFill)
                        )
                }
            },
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    openButton

                    notePreview

                    actionRow

                    if utility.hotkeyRegistrationFailed {
                        DieuthynoBanner {
                            Text("That shortcut is already in use by another app or macOS.")
                                .font(.system(size: 10.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let error = utility.lastSaveError {
                        DieuthynoBanner {
                            Text("Couldn't save the note: \(error)")
                                .font(.system(size: 10.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            },
            footerLeading: {
                Text(utility.noteFileDisplayPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        )
        .onAppear {
            utility.refreshNoteSnapshot()
        }
    }

    private var openButton: some View {
        Button {
            utility.openNote()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                Text(utility.isNoteOpen ? "Focus Quick Note" : "Open Quick Note")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if let shortcut = utility.configuration.toggleShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .opacity(0.8)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .disabled(!utility.isEnabled)
    }

    // MARK: - Preview

    private var notePreview: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
        VStack(alignment: .leading, spacing: 6) {
            if utility.noteStats.isEmpty {
                Text("Your note is empty.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(utility.noteStats.preview)
                    .font(.system(size: 11.5))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("\(utility.noteStats.wordCountLabel) · \(utility.noteStats.characterCountLabel)")
                Text(savedLabel)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        }
    }

    private var savedLabel: String {
        guard let lastSavedAt = utility.lastSavedAt else {
            return "Not saved yet"
        }
        return "Saved \(Self.relativeDateFormatter.localizedString(for: lastSavedAt, relativeTo: Date()))"
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                utility.copyNote()
            } label: {
                Label("Copy note", systemImage: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(utility.noteStats.isEmpty)

            Button {
                utility.revealFileInFinder()
            } label: {
                Label("Reveal file", systemImage: "folder")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.descriptor.category.tint
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
