import SwiftUI
import WidgetKit

struct NotionistEntry: TimelineEntry {
    enum Message {
        case notConfigured
        case allClear
        case error(String)
    }

    let date: Date
    let title: String
    /// Outstanding items in display order (overdue → upcoming → undated).
    let items: [TimelineItem]
    let message: Message?

    var overdueCount: Int { items.filter { $0.bucket(now: date) == .overdue }.count }
}

struct NotionistProvider: TimelineProvider {
    func placeholder(in context: Context) -> NotionistEntry {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        return NotionistEntry(
            date: .now,
            title: AppSettings.defaultTitle,
            items: [
                TimelineItem(id: "1", name: "Send weekly update", date: day(-1), status: "In progress"),
                TimelineItem(id: "2", name: "Design review", date: day(0), status: "In progress"),
                TimelineItem(id: "3", name: "Ship the update", date: day(1), status: "Not started"),
                TimelineItem(id: "4", name: "Plan next sprint", date: day(3), status: "Planned"),
                TimelineItem(id: "5", name: "Quarterly retro", date: day(9), status: "Planned"),
                TimelineItem(id: "6", name: "Read later", date: nil, status: nil)
            ],
            message: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (NotionistEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        Task { completion(await makeEntry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NotionistEntry>) -> Void) {
        Task {
            let entry = await makeEntry()
            // Refresh every 30 minutes, and right after midnight so "Today" stays correct.
            let calendar = Calendar.current
            let halfHour = calendar.date(byAdding: .minute, value: 30, to: .now) ?? .now.addingTimeInterval(1_800)
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? halfHour
            completion(Timeline(entries: [entry], policy: .after(min(halfHour, midnight.addingTimeInterval(60)))))
        }
    }

    private func makeEntry() async -> NotionistEntry {
        let settings = AppSettingsRepository.load()
        guard settings.isConfigured else {
            return NotionistEntry(date: .now, title: settings.title, items: [], message: .notConfigured)
        }

        do {
            let items = try await NotionService().fetchTimelineItems(settings: settings).actionable()
            return NotionistEntry(
                date: .now,
                title: settings.title,
                items: items,
                message: items.isEmpty ? .allClear : nil
            )
        } catch {
            return NotionistEntry(date: .now, title: settings.title, items: [], message: .error(error.userMessage))
        }
    }
}

// MARK: - Views

struct NotionistWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NotionistEntry

    private var limit: Int {
        switch family {
        case .systemSmall: return 3
        case .systemMedium: return 4
        default: return 8
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            header

            if let message = entry.message {
                messageView(message)
            } else {
                let visible = Array(entry.items.prefix(limit))
                VStack(alignment: .leading, spacing: family == .systemLarge ? 7 : 5) {
                    ForEach(visible) { item in
                        row(for: item)
                    }
                }
                Spacer(minLength: 0)
                if entry.items.count > visible.count {
                    Text("+\(entry.items.count - visible.count) more")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: entry.message == nil ? "notionist://tasks" : "notionist://settings"))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "checklist")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .widgetAccentable()
            Text(entry.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            if entry.overdueCount > 0 {
                badge("\(entry.overdueCount)", systemImage: "exclamationmark", tint: .orange)
            } else if !entry.items.isEmpty {
                badge("\(entry.items.count)", systemImage: nil, tint: .accentColor)
            }
        }
    }

    private func badge(_ text: String, systemImage: String?, tint: Color) -> some View {
        HStack(spacing: 2) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.bold))
        .monospacedDigit()
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.18), in: Capsule())
        .widgetAccentable()
    }

    @ViewBuilder
    private func row(for item: TimelineItem) -> some View {
        let content = WidgetRow(item: item, now: entry.date, family: family)
        if let url = item.url {
            Link(destination: url) { content }
        } else {
            content
        }
    }

    @ViewBuilder
    private func messageView(_ message: NotionistEntry.Message) -> some View {
        Spacer(minLength: 0)
        VStack(alignment: .leading, spacing: 4) {
            switch message {
            case .notConfigured:
                Label("Not connected", systemImage: "link.badge.plus")
                    .font(.subheadline.weight(.semibold))
                Text("Open Notionist to connect your database.")
            case .allClear:
                Label("All clear", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                Text("Nothing due. Enjoy the calm.")
            case let .error(text):
                Label("Couldn’t refresh", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(text).lineLimit(3)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        Spacer(minLength: 0)
    }
}

private struct WidgetRow: View {
    let item: TimelineItem
    let now: Date
    let family: WidgetFamily

    var body: some View {
        let bucket = item.bucket(now: now)
        HStack(alignment: family == .systemSmall ? .top : .center, spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(bucket.tint)
                .frame(width: 3, height: family == .systemLarge && item.status != nil ? 26 : 14)
                .widgetAccentable()

            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if let label = item.dateLabel(now: now) {
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(bucket == .overdue ? Color.orange : Color.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if family == .systemLarge, let status = item.status {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(StatusPalette.color(for: status))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let label = item.dateLabel(now: now) {
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(bucket == .overdue ? Color.orange : Color.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct WidgetBackground: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.fill.tertiary)
            LinearGradient(
                colors: [Color.accentColor.opacity(0.22), Color.purple.opacity(0.08), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

struct NotionistWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NotionistWidgetKind.value, provider: NotionistProvider()) { entry in
            NotionistWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
        }
        .configurationDisplayName("Notionist")
        .description("Overdue and upcoming work from your Notion database.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct NotionistWidgetBundle: WidgetBundle {
    var body: some Widget { NotionistWidget() }
}
