import Foundation
import SwiftUI

struct TimelineItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    /// `nil` if the Notion date property is missing, empty, or unparseable.
    let date: Date?
    /// `false` for date-only values such as `2026-12-14`.
    let hasTime: Bool
    let status: String?
    let url: URL?

    init(id: String, name: String, date: Date?, hasTime: Bool = false, status: String?, url: URL? = nil) {
        self.id = id
        self.name = name
        self.date = date
        self.hasTime = hasTime
        self.status = status
        self.url = url
    }
}

// MARK: - Grouping

enum TaskBucket: Int, CaseIterable, Identifiable, Comparable {
    case overdue, today, tomorrow, thisWeek, later, someday, earlier

    var id: Int { rawValue }

    static func < (lhs: TaskBucket, rhs: TaskBucket) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .overdue: return "Overdue"
        case .today: return "Today"
        case .tomorrow: return "Tomorrow"
        case .thisWeek: return "Next 7 Days"
        case .later: return "Later"
        case .someday: return "No Date"
        case .earlier: return "Earlier"
        }
    }

    var systemImage: String {
        switch self {
        case .overdue: return "exclamationmark.circle.fill"
        case .today: return "star.circle.fill"
        case .tomorrow: return "sunrise.fill"
        case .thisWeek: return "calendar"
        case .later: return "calendar.badge.clock"
        case .someday: return "tray.fill"
        case .earlier: return "clock.arrow.circlepath"
        }
    }

    var tint: Color {
        switch self {
        case .overdue: return .orange
        case .today: return .accentColor
        case .tomorrow: return .indigo
        case .thisWeek: return .teal
        case .later: return .purple
        case .someday, .earlier: return .secondary
        }
    }

    /// Buckets that represent outstanding work (shown in the widget).
    var isActionable: Bool { self != .earlier }
}

struct TaskGroup: Identifiable {
    let bucket: TaskBucket
    let items: [TimelineItem]
    var id: TaskBucket { bucket }
}

extension TimelineItem {
    /// Past-dated rows only count as "overdue" if they carry a status (so we
    /// know they're not done) or are recent; older status-less rows are
    /// treated as history rather than nagging the user.
    static let overdueWindowDays = 14

    func bucket(now: Date = .now, calendar: Calendar = .current) -> TaskBucket {
        guard let date else { return .someday }
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let offset = calendar.dateComponents([.day], from: today, to: day).day ?? 0

        if offset < 0 {
            return (status != nil || offset >= -Self.overdueWindowDays) ? .overdue : .earlier
        }
        switch offset {
        case 0: return .today
        case 1: return .tomorrow
        case 2...7: return .thisWeek
        default: return .later
        }
    }

    func dateLabel(now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        let today = calendar.startOfDay(for: now)
        let offset = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
        let time = hasTime ? date.formatted(date: .omitted, time: .shortened) : nil

        let day: String
        switch offset {
        case 0: return time ?? "Today"
        case 1: day = "Tomorrow"
        case -1: day = "Yesterday"
        case 2...6: day = date.formatted(.dateTime.weekday(.abbreviated))
        default:
            if calendar.isDate(date, equalTo: now, toGranularity: .year) {
                day = date.formatted(.dateTime.month(.abbreviated).day())
            } else {
                day = date.formatted(.dateTime.month(.abbreviated).day().year())
            }
        }
        return [day, time].compactMap { $0 }.joined(separator: " ")
    }
}

extension Array where Element == TimelineItem {
    func grouped(now: Date = .now) -> [TaskGroup] {
        let buckets = Dictionary(grouping: self) { $0.bucket(now: now) }
        return TaskBucket.allCases.compactMap { bucket in
            guard var items = buckets[bucket], !items.isEmpty else { return nil }
            if bucket == .earlier { items.reverse() } // most recent history first
            return TaskGroup(bucket: bucket, items: items)
        }
    }

    /// Outstanding items in display order: overdue, upcoming, then undated.
    func actionable(now: Date = .now) -> [TimelineItem] {
        grouped(now: now)
            .filter { $0.bucket.isActionable }
            .flatMap(\.items)
    }
}

// MARK: - Status colours

enum StatusPalette {
    static func color(for status: String) -> Color {
        let value = status.lowercased()
        if value.contains("block") || value.contains("stuck") { return .red }
        if value.contains("progress") || value.contains("doing") || value.contains("active") { return .blue }
        if value.contains("review") || value.contains("testing") { return .purple }
        if value.contains("wait") || value.contains("hold") { return .yellow }
        if value.contains("done") || value.contains("complete") { return .green }
        if value.contains("not started") || value.contains("todo") || value.contains("to do")
            || value.contains("backlog") || value.contains("planned") { return .gray }
        return .teal
    }
}
