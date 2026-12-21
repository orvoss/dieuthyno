import AppKit
import DieuthynoCore
import SwiftUI

public struct FileShelfPopoverView: View {
    @Bindable var utility: FileShelfUtility
    let openSettings: () -> Void

    public init(utility: FileShelfUtility, openSettings: @escaping () -> Void) {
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
                                .fill(Color.primary.opacity(0.07))
                        )
                }
            },
            content: {
                toggleShelfButton

                stagedItemsSection

                actionRow

                if utility.hotkeyRegistrationFailed {
                    DieuthynoBanner(tint: .orange, padding: 8) {
                        Text("That shortcut is already in use by another app or macOS.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            },
            footerLeading: {
                Text("\(utility.configuration.preferredEdge.displayName) · \(utility.configuration.sizePreset.displayName)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        )
    }

    private var toggleShelfButton: some View {
        Button {
            utility.performDirectAction()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: utility.isShelfVisible ? "eye.slash" : "tray.and.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                Text(utility.isShelfVisible ? "Hide Floating Shelf" : "Open Floating Shelf")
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

    // MARK: - Staged Items Summary

    private var stagedItemsSection: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 10) {
          VStack(alignment: .leading, spacing: 6) {
            if utility.items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No files staged")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(triggerHintText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(Array(utility.items.prefix(4))) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.kind.symbolName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)

                        Text(item.displayName)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        Button {
                            utility.quickLookItem(id: item.id)
                        } label: {
                            Image(systemName: "eye")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Quick Look")

                        Button {
                            utility.removeItem(id: item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove from shelf")
                    }
                }

                if utility.items.count > 4 {
                    Text("+\(utility.items.count - 4) more staged")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
          }
        }
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                utility.addFilesViaOpenPanel()
            } label: {
                Label("Stage Files…", systemImage: "plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!utility.isEnabled)

            Button {
                utility.clearAll()
            } label: {
                Label("Clear All", systemImage: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(utility.items.isEmpty)
        }
    }

    private var triggerHintText: String {
        var triggers: [String] = []
        if utility.configuration.revealOnShakeDuringDrag {
            triggers.append("shake pointer while dragging")
        }
        if utility.configuration.revealOnModifierDuringDrag {
            triggers.append("hold \(utility.configuration.dragRevealModifier.displayName) while dragging")
        }
        if utility.configuration.revealOnEdgeHoverDuringDrag {
            if utility.configuration.preferredEdge == .nearCursor {
                triggers.append("drag to a screen edge")
            } else {
                triggers.append("drag to the \(utility.configuration.preferredEdge.displayName.lowercased())")
            }
        }
        if triggers.isEmpty {
            return "Open the floating shelf from the menu bar or global shortcut to drop items."
        }
        return "To reveal automatically: " + triggers.joined(separator: ", or ") + "."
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
