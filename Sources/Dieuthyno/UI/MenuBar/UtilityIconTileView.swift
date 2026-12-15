import AppKit
import DieuthynoCore
import SwiftUI

public struct UtilityIconTileView: View {
    let utility: any DieuthynoUtility
    let isSelected: Bool
    let clickBehavior: UtilityTileClickBehavior
    let isPinned: Bool
    var isFavorite: Bool = false
    var isHiddenInHub: Bool = false
    let onPrimaryAction: (_ optionPressed: Bool) -> Void
    let onToggleEnabled: () -> Void
    let onInspect: () -> Void
    let onTogglePin: () -> Void
    var onToggleFavorite: () -> Void = {}
    var onToggleHiddenInHub: () -> Void = {}
    let onOpenSettings: () -> Void

    @State private var isHovering: Bool = false

    public var body: some View {
        Button {
            let optionPressed = NSEvent.modifierFlags.contains(.option)
            onPrimaryAction(optionPressed)
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(badgeBackground)
                        .frame(width: 36, height: 36)
                        .overlay(
                            Image(systemName: utility.descriptor.symbolName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(badgeForeground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(badgeBorder, lineWidth: 0.75)
                        )

                    statusBadgeDot

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(2.5)
                            .background(Circle().fill(Color.accentColor))
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .offset(x: -2, y: 2)
                    }

                    if utility.prefersDirectTileAction {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(badgeForeground)
                            .frame(width: 12, height: 12)
                            .background(
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Circle().fill(Color.black.opacity(0.18)))
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .offset(x: 2, y: 2)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 36, height: 36)

                HStack(spacing: 2) {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(Color.yellow)
                            .accessibilityLabel("Favorite")
                    }
                    Text(utility.descriptor.shortName)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                }
            }
            .opacity(isHiddenInHub ? 0.55 : 1.0)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(minWidth: 64)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tileBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.25)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tooltipText)
        .contextMenu {
            Button(utility.isEnabled ? "Turn Off" : "Turn On") {
                onToggleEnabled()
            }
            Button(isSelected ? "Hide Controls" : "Show Controls") {
                onInspect()
            }
            Button(isPinned ? "Hide from Menu Bar" : "Show in Menu Bar") {
                onTogglePin()
            }
            Button(isFavorite ? "Remove from Favorites" : "Favorite") {
                onToggleFavorite()
            }
            Button(isHiddenInHub ? "Show in Hub" : "Hide from Hub") {
                onToggleHiddenInHub()
            }
            Divider()
            Button("Settings…") {
                onOpenSettings()
            }
        }
    }

    @ViewBuilder
    private var statusBadgeDot: some View {
        switch utility.healthState {
        case .active:
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
                .overlay(
                    Circle()
                        .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                )
                .offset(x: 2, y: -2)

        case .needsPermission, .error:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white, .orange)
                .offset(x: 3, y: -3)

        case .disabled:
            EmptyView()
        }
    }

    private var badgeBackground: Color {
        switch utility.healthState {
        case .active:
            return Color.accentColor
        case .needsPermission, .error:
            return Color.orange.opacity(0.88)
        case .disabled:
            return Color.primary.opacity(0.08)
        }
    }

    private var badgeForeground: Color {
        switch utility.healthState {
        case .active, .needsPermission, .error:
            return .white
        case .disabled:
            return .secondary
        }
    }

    private var badgeBorder: Color {
        switch utility.healthState {
        case .active:
            return Color.white.opacity(0.18)
        case .needsPermission, .error:
            return Color.white.opacity(0.20)
        case .disabled:
            return Color.primary.opacity(0.08)
        }
    }

    private var tileBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.12)
        }
        if isHovering {
            return Color.primary.opacity(0.06)
        }
        return Color.clear
    }

    private var tooltipText: String {
        let state = utility.healthState.statusLabel
        if utility.prefersDirectTileAction {
            return "\(utility.descriptor.name) (\(state)) — Click to open, Option-click or right-click for controls"
        }
        switch clickBehavior {
        case .openControls:
            return "\(utility.descriptor.name) (\(state)) — Click for controls, Option-click to toggle"
        case .quickToggle:
            return "\(utility.descriptor.name) (\(state)) — Click to toggle, Option-click for controls"
        }
    }
}
