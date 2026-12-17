//
//  CalendarModel.swift
//  Calendr
//
//  Created by Paker on 31/12/20.
//  Original source: https://github.com/pakerwreah/Calendr
//

import Cocoa

struct CalendarModel: Equatable, Identifiable {
    let id: String
    let account: String
    let title: String
    let color: NSColor
    let isSubscribed: Bool
    let isReminder: Bool // true if this is a reminder calendar
    let allowsContentModifications: Bool

    init(
        id: String,
        account: String,
        title: String,
        color: NSColor,
        isSubscribed: Bool,
        isReminder: Bool,
        allowsContentModifications: Bool = true
    ) {
        self.id = id
        self.account = account
        self.title = title
        self.color = color
        self.isSubscribed = isSubscribed
        self.isReminder = isReminder
        self.allowsContentModifications = allowsContentModifications
    }
}
