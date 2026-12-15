//
//  NotchCatView.swift
//  boringNotch
//
//  Cute animated idle cat that runs across the minimised notch bar, sits,
//  stretches, lies down in a loaf, and curls up to nap with floating z's.
//

import Defaults
import SwiftUI

// MARK: - SwiftUI Views

struct NotchCatStageView: View {
    let style: NotchCatStyle
    let externalSimulation: NotchCatSimulation?
    let tunnelRange: ClosedRange<CGFloat>?
    @State private var ownedSimulation = NotchCatSimulation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        style: NotchCatStyle,
        externalSimulation: NotchCatSimulation? = nil,
        tunnelRange: ClosedRange<CGFloat>? = nil
    ) {
        self.style = style
        self.externalSimulation = externalSimulation
        self.tunnelRange = tunnelRange
    }

    private var activeSimulation: NotchCatSimulation {
        externalSimulation ?? ownedSimulation
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 24.0)) { timeline in
            Canvas(rendersAsynchronously: false) { context, size in
                let snapshot = activeSimulation.step(
                    now: timeline.date,
                    width: size.width,
                    reduceMotion: reduceMotion,
                    tunnelRange: tunnelRange
                )
                NotchCatRenderer.draw(
                    in: context,
                    size: size,
                    snapshot: snapshot,
                    style: style,
                    tunnelRange: tunnelRange
                )
            }
        }
        .accessibilityLabel("Animated notch cat")
    }
}

struct NotchCatClosedView: View {
    @EnvironmentObject var vm: BoringViewModel
    @Default(.notchCatStyle) var catStyle

    private let wingWidth: CGFloat = 34

    var body: some View {
        if vm.hasPhysicalNotch {
            // Keep exact closed notch height (no extra vertical depth).
            // The cat lives on the left/right wings beside the physical camera notch
            // and darts behind the camera bezel to pop out the opposite wing.
            let centerWidth = max(0, vm.closedNotchSize.width)
            let totalWidth = wingWidth + centerWidth + wingWidth
            let tunnel = wingWidth...(wingWidth + centerWidth)

            NotchCatStageView(style: catStyle, tunnelRange: tunnel)
                .frame(width: totalWidth, height: vm.effectiveClosedNotchHeight)
        } else {
            // Non-notch displays have no camera cutout: stay at exact closed notch size.
            NotchCatStageView(style: catStyle)
                .frame(
                    width: max(120, vm.closedNotchSize.width - 20),
                    height: vm.effectiveClosedNotchHeight
                )
        }
    }
}

struct NotchCatPreviewCard: View {
    let style: NotchCatStyle
    @State private var simulation = NotchCatSimulation()

    private let previewWidth: CGFloat = 200

    init(style: NotchCatStyle) {
        self.style = style
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                NotchCatStageView(style: style, externalSimulation: simulation)
                    .frame(width: previewWidth, height: 26)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 3)
            }
            .background(.black)
            .clipShape(NotchShape(topCornerRadius: 6, bottomCornerRadius: 14))
            .overlay(
                NotchShape(topCornerRadius: 6, bottomCornerRadius: 14)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                simulation.cyclePreviewActivity(width: previewWidth)
            }
            .help("Click to cycle poses")

            VStack(alignment: .leading, spacing: 2) {
                Text("Live preview")
                    .font(.caption.weight(.medium))
                Text("Click the bar to cycle run, lie down, sleep, stretch, and sit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    VStack(spacing: 16) {
        ForEach(NotchCatStyle.allCases) { style in
            NotchCatPreviewCard(style: style)
        }
    }
    .padding()
}
