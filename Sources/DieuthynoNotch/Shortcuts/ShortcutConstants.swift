//
//  Constants.swift
//  boringNotch
//
//  Created by Richard Kunkli on 16/08/2024.
//

import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    static let clipboardHistoryPanel = Self("clipboardHistoryPanel", default: .init(.c, modifiers: [.option, .command]))
    static let toggleSneakPeek = Self("toggleSneakPeek", default: .init(.h, modifiers: [.command, .shift]))
    static let toggleNotchOpen = Self("toggleNotchOpen", default: .init(.i, modifiers: [.command, .shift]))
    static let openOmniaNotch = Self("openOmniaNotch", default: .init(.o, modifiers: [.option, .command]))
    static let openProtonPass = Self("openProtonPass", default: .init(.p, modifiers: [.option, .command]))
    static let openAIUsage = Self("openAIUsage", default: .init(.u, modifiers: [.option, .command]))
    static let openCalendar = Self("openCalendar")
}
