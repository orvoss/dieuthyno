//
//  TabButton.swift
//  boringNotch
//
//  Created by Hugo Persson on 2024-08-24.
//

import SwiftUI

struct TabButton: View {
    let label: String
    let icon: String
    let selected: Bool
    var isOmniaLogo: Bool = false
    var hasUnread: Bool = false
    var compactPadding: Bool = false
    var horizontalPadding: CGFloat? = nil
    let onClick: () -> Void
    
    var body: some View {
        Button(action: onClick) {
            Group {
                if isOmniaLogo {
                    OmniaLogoIcon(
                        size: HeaderIconMetrics.glyphSize,
                        // Unreads are shown by colour alone, no count.
                        color: hasUnread ? OmniaBrand.purple : (selected ? .white : .gray)
                    )
                } else {
                    Image(systemName: icon)
                        .font(.system(size: HeaderIconMetrics.symbolPointSize, weight: .semibold))
                }
            }
            .frame(width: HeaderIconMetrics.glyphSize, height: HeaderIconMetrics.glyphSize)
            .padding(.horizontal, horizontalPadding ?? (compactPadding ? 11 : 15))
            .frame(maxHeight: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(PlainButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Shared sizing so tab glyphs and header buttons line up at one visual size.
enum HeaderIconMetrics {
    /// Box every glyph (SF Symbol or custom logo) is drawn in.
    static let glyphSize: CGFloat = 15
    /// SF Symbol point size that optically fills `glyphSize`.
    static let symbolPointSize: CGFloat = 13
    /// Hit target for the round buttons on the right of the header.
    static let buttonSize: CGFloat = 28
}

#Preview {
    TabButton(label: "Home", icon: "tray.fill", selected: true) {
        print("Tapped")
    }
}
