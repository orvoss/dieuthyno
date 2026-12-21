import AppKit
import DieuthynoCore
import SwiftUI

public struct UtilityIconTileView: View {
    let utility: any DieuthynoUtility
    let isSelected: Bool
    var isHighlighted: Bool = false
    let clickBehavior: UtilityTileClickBehavior
    let isPinned: Bool
    var isFavorite: Bool = false
    var showFavoriteBadge: Bool = true
    var isHiddenInHub: Bool = false
    let onPrimaryAction: (_ optionPressed: Bool) -> Void
    let onToggleEnabled: () -> Void
    let onInspect: () -> Void
    let onTogglePin: () -> Void
    var onToggleFavorite: () -> Void = {}
    var onToggleHiddenInHub: () -> Void = {}
    let onOpenSettings: () -> Void

    @State private var isHovering: Bool = false

    private var isActive: Bool {
        utility.healthState.isHealthyActive
    }

    private var categoryTint: Color {
        utility.descriptor.category.tint
    }

    private var needsAttention: Bool {
        utility.healthState.needsAttention
    }

    public var body: some View {
        Button {
            let optionPressed = NSEvent.modifierFlags.contains(.option)
            onPrimaryAction(optionPressed)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                        .fill(badgeBackground)
                        .frame(width: 36, height: 36)
                        .overlay(
                            Image(systemName: utility.descriptor.symbolName)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(badgeForeground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                                .strokeBorder(badgeBorder, lineWidth: 0.75)
                        )

                    cornerIndicator

                    if utility.prefersDirectTileAction && isHovering {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 13, height: 13)
                            .background(
                                Circle()
                                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .offset(x: 3, y: 3)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 36, height: 36)

                HStack(spacing: 2.5) {
                    if isFavorite && showFavoriteBadge {
                        Image(systemName: "star.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(Color.yellow)
                            .accessibilityLabel("Favorite")
                    }
                    Text(utility.descriptor.shortName)
                        .font(.system(size: 10.5, weight: (isSelected || isActive) ? .medium : .regular))
                        .foregroundStyle(labelForeground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
            }
            .opacity(isHiddenInHub ? 0.5 : 1.0)
            .padding(.horizontal, 4)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .fill(tileBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                    .strokeBorder(tileBorder, lineWidth: isHighlighted ? 1.5 : (isSelected ? 1.25 : 0.5))
            )
            .contentShape(RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tooltipText)
        .accessibilityValue(utility.healthState.statusLabel)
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
    private var cornerIndicator: some View {
        if needsAttention {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white, .orange)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 3.5, y: -3.5)
        } else if isPinned {
            Image(systemName: "pin.fill")
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 12, height: 12)
                .background(Circle().fill(Color.accentColor))
                .overlay(
                    Circle()
                        .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 3, y: -3)
        }
    }

    private var badgeBackground: Color {
        switch utility.healthState {
        case .active:
            return categoryTint.opacity(isHovering ? 0.24 : 0.17)
        case .needsPermission, .error:
            return Color.orange.opacity(isHovering ? 0.24 : 0.17)
        case .disabled:
            return Color.primary.opacity(isHovering ? 0.10 : 0.055)
        }
    }

    private var badgeForeground: Color {
        switch utility.healthState {
        case .active:
            return categoryTint
        case .needsPermission, .error:
            return Color.orange
        case .disabled:
            return .secondary
        }
    }

    private var badgeBorder: Color {
        switch utility.healthState {
        case .active:
            return categoryTint.opacity(isHovering ? 0.38 : 0.24)
        case .needsPermission, .error:
            return Color.orange.opacity(0.38)
        case .disabled:
            return Color.primary.opacity(0.07)
        }
    }

    private var labelForeground: Color {
        if isSelected || isActive || needsAttention {
            return .primary
        }
        return .secondary
    }

    private var tileBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.12)
        }
        if isHovering || isHighlighted {
            return Color.primary.opacity(0.065)
        }
        return Color.clear
    }

    private var tileBorder: Color {
        if isHighlighted {
            return Color.accentColor.opacity(0.8)
        }
        if isSelected {
            return Color.accentColor.opacity(0.6)
        }
        if isHovering {
            return Color.primary.opacity(0.08)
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
