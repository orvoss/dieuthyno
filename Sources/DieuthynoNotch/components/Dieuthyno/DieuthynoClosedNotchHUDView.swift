//
//  DieuthynoClosedNotchHUDView.swift
//  boringNotch
//
//  Transient closed-notch HUD toast for dieuthyno hotkey toggles, Top Up changes, and speed tests.
//

import DieuthynoCore
import SwiftUI

struct DieuthynoClosedNotchHUDView: View {
    let event: DieuthynoBridgeHUDEvent
    let closedNotchWidth: CGFloat
    let closedNotchHeight: CGFloat

    private var accentColor: Color {
        switch event.accent {
        case .green:
            return Color(red: 0.40, green: 0.86, blue: 0.56)
        case .blue:
            return Color(red: 0.42, green: 0.72, blue: 1.0)
        case .orange:
            return .orange
        case .gray:
            return Color.white.opacity(0.65)
        case .accent:
            return .effectiveAccent
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: event.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor)

                Text(event.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, 4)

            Rectangle()
                .fill(.black)
                .frame(width: max(closedNotchWidth + 10, 40))

            HStack {
                Text(event.subtitle)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.trailing, 4)
        }
        .frame(height: closedNotchHeight, alignment: .center)
    }
}
