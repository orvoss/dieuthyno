//
//  TabSelectionView.swift
//  boringNotch
//
//  Created by Hugo Persson on 2024-08-25.
//

import Defaults
import SwiftUI

struct TabModel: Identifiable {
    let id: NotchViews
    let label: String
    let icon: String
    let view: NotchViews
}

struct TabSelectionView: View {
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var omniaManager = OmniaManager.shared
    @Default(.boringShelf) var boringShelf
    @Default(.showCalendar) var showCalendar
    @Default(.enableMaccyClipboard) var enableMaccyClipboard
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.enableOmnia) var enableOmnia
    @Default(.enableProtonPass) var enableProtonPass
    @Namespace var animation

    private var visibleTabs: [TabModel] {
        var result = [TabModel(id: .home, label: "Home", icon: "house.fill", view: .home)]
        if boringShelf {
            result.append(TabModel(id: .shelf, label: "Shelf", icon: "tray.fill", view: .shelf))
        }
        if showCalendar {
            result.append(TabModel(id: .calendar, label: "Calendar", icon: "calendar", view: .calendar))
        }
        if enableMaccyClipboard {
            result.append(TabModel(id: .clipboard, label: "Maccy", icon: "doc.on.clipboard.fill", view: .clipboard))
        }
        if enableAIUsage {
            result.append(TabModel(id: .aiUsage, label: "AI", icon: "chart.bar.fill", view: .aiUsage))
        }
        if enableOmnia {
            result.append(TabModel(id: .omnia, label: "omnia", icon: "", view: .omnia))
        }
        if enableProtonPass {
            result.append(TabModel(id: .protonPass, label: "Proton Pass", icon: "key.fill", view: .protonPass))
        }
        return result
    }

    var body: some View {
        let tabs = visibleTabs
        let isCompact = tabs.count >= 4
        let tabHorizontalPadding: CGFloat = tabs.count >= 6 ? 8 : (isCompact ? 11 : 15)
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                    TabButton(
                        label: tab.label,
                        icon: tab.icon,
                        selected: coordinator.currentView == tab.view,
                        isOmniaLogo: tab.view == .omnia,
                        hasUnread: tab.view == .omnia && omniaManager.totalUnreadCount > 0,
                        compactPadding: isCompact,
                        horizontalPadding: tabHorizontalPadding
                    ) {
                        withAnimation(.smooth) {
                            coordinator.currentView = tab.view
                        }
                    }
                    .frame(height: 26)
                    .foregroundStyle(tab.view == coordinator.currentView ? .white : .gray)
                    .background {
                        // Only the active tab carries the matched-geometry indicator, so there is
                        // exactly one source for "capsule" at any time.
                        if tab.view == coordinator.currentView {
                            Capsule()
                                .fill(Color(nsColor: .secondarySystemFill))
                                .matchedGeometryEffect(id: "capsule", in: animation)
                        }
                    }
            }
        }
        .clipShape(Capsule())
    }
}

#Preview {
    BoringHeader().environmentObject(BoringViewModel())
}
