//
//  EventModel.swift
//  Calendr
//
//  Created by Paker on 24/12/20.
//  Original source: https://github.com/pakerwreah/Calendr
//  Modified by Alexander on 2025-05-18.
//

import Foundation

struct EventModel: Equatable, Identifiable {
    let id: String
    let eventIdentifier: String?
    let occurrenceDate: Date?
    let start: Date
    let end: Date
    let title: String
    let location: String?
    let notes: String?
    let url: URL?
    let isAllDay: Bool
    let type: EventType
    let calendar: CalendarModel
    let participants: [Participant]
    let timeZone: TimeZone?
    let hasRecurrenceRules: Bool
    let priority: Priority?

    init(
        id: String,
        eventIdentifier: String? = nil,
        occurrenceDate: Date? = nil,
        start: Date,
        end: Date,
        title: String,
        location: String?,
        notes: String?,
        url: URL?,
        isAllDay: Bool,
        type: EventType,
        calendar: CalendarModel,
        participants: [Participant],
        timeZone: TimeZone?,
        hasRecurrenceRules: Bool,
        priority: Priority?
    ) {
        self.id = id
        self.eventIdentifier = eventIdentifier
        self.occurrenceDate = occurrenceDate
        self.start = start
        self.end = end
        self.title = title
        self.location = location
        self.notes = notes
        self.url = url
        self.isAllDay = isAllDay
        self.type = type
        self.calendar = calendar
        self.participants = participants
        self.timeZone = timeZone
        self.hasRecurrenceRules = hasRecurrenceRules
        self.priority = priority
    }
}

enum AttendanceStatus: Comparable {
    case accepted
    case maybe
    case pending
    case declined
    case unknown

    private var comparisonValue: Int {
        switch self {
        case .accepted: return 1
        case .maybe: return 2
        case .declined: return 3
        case .pending: return 4
        case .unknown: return 5
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.comparisonValue < rhs.comparisonValue
    }
}

enum EventType: Equatable {
    case event(AttendanceStatus)
    case birthday
    case reminder(completed: Bool)
}

enum EventStatus: Equatable {
    case upcoming
    case inProgress
    case ended
}

extension EventType {
    var isEvent: Bool { if case .event = self { return true } else { return false } }
    var isBirthday: Bool { self ~= .birthday }
    var isReminder: Bool { if case .reminder = self { return true } else { return false } }
}

extension EventModel {
    /// Stable identifier that distinguishes individual occurrences of recurring events.
    var occurrenceID: String {
        let anchor = occurrenceDate ?? start
        return "\(id)_\(Int(anchor.timeIntervalSince1970))"
    }

    /// Whether the event can be edited or deleted directly in the notch calendar editor.
    var isEditable: Bool {
        !type.isReminder
            && !type.isBirthday
            && !calendar.isSubscribed
            && calendar.allowsContentModifications
    }

    var eventStatus: EventStatus {
        if start > Date() {
            return .upcoming
        } else if end > Date() {
            return .inProgress
        } else {
            return .ended
        }
    }

    var attendance: AttendanceStatus { if case .event(let attendance) = type { return attendance } else { return .unknown } }

    var isMeeting: Bool { !participants.isEmpty }

    func calendarAppURL() -> URL? {
        guard let id = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        guard !type.isReminder else {
            return URL(string: "x-apple-reminderkit://remcdreminder/\(id)")
        }

        let date: String
        if hasRecurrenceRules {
            let formatter = DateFormatter()
            // The URL must not follow the user's calendar or 12-hour settings.
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
            if !isAllDay {
                formatter.timeZone = .init(secondsFromGMT: 0)
            }
            if let formattedDate = formatter.string(for: start) {
                date = "/\(formattedDate)"
            } else {
                return nil
            }
        } else {
            date = ""
        }
        return URL(string: "ical://ekevent\(date)/\(id)?method=show&options=more")
    }
}

struct Participant: Hashable {
    let name: String
    let status: AttendanceStatus
    let isOrganizer: Bool
    let isCurrentUser: Bool
}

enum Priority {
    case high
    case medium
    case low
}
