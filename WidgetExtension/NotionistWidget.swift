import SwiftUI
import WidgetKit

struct NotionistEntry: TimelineEntry {
    let date: Date
    let title: String
    let items: [TimelineItem]
    let message: String?
}

struct NotionistProvider: TimelineProvider {
    func placeholder(in context: Context) -> NotionistEntry {
        NotionistEntry(
            date: .now,
            title: "My Notion Tasks",
            items: [
                TimelineItem(id: "1", name: "Design review", date: .now, status: "In progress"),
                TimelineItem(id: "2", name: "Ship the update", date: .now.addingTimeInterval(86_400), status: "Planned")
            ],
            message: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (NotionistEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NotionistEntry>) -> Void) {
        Task {
            let settings = AppSettingsRepository.load()
            let entry: NotionistEntry

            if !settings.isConfigured {
                entry = NotionistEntry(
                    date: .now,
                    title: settings.title,
                    items: [],
                    message: "Open Notionist to connect your workspace."
                )
            } else {
                do {
                    let allItems = try await NotionService().fetchTimelineItems(settings: settings)
                    let selection = displayItems(from: allItems, for: context.family)
                    entry = NotionistEntry(
                        date: .now,
                        title: settings.title,
                        items: selection,
                        message: selection.isEmpty ? "No tasks found." : nil
                    )
                } catch {
                    entry = NotionistEntry(
                        date: .now,
                        title: settings.title,
                        items: [],
                        message: error.userMessage
                    )
                }
            }

            let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now.addingTimeInterval(1_800)
            completion(Timeline(entries: [entry], policy: .after(refresh)))
        }
    }

    private func displayItems(from items: [TimelineItem], for family: WidgetFamily) -> [TimelineItem] {
        let upcoming = items.filter { item in
            guard let date = item.date else { return true }
            return date >= Calendar.current.startOfDay(for: .now)
        }
        let limit = family == .systemLarge ? 8 : 4
        if !upcoming.isEmpty {
            return Array(upcoming.prefix(limit))
        }
        return Array(items.suffix(limit).reversed())
    }
}

struct NotionistWidgetView: View {
    let entry: NotionistEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.title)
                .font(.headline)
                .lineLimit(1)

            if let message = entry.message {
                Spacer()
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(entry.items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Circle()
                            .fill(.tint)
                            .frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(metadata(for: item))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .widgetURL(URL(string: "notionist://settings"))
    }

    private func metadata(for item: TimelineItem) -> String {
        let date = item.date?.formatted(.dateTime.month(.abbreviated).day())
        return [date, item.status].compactMap { $0 }.joined(separator: " • ")
    }
}

struct NotionistWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NotionistWidgetKind.value, provider: NotionistProvider()) { entry in
            NotionistWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Notionist")
        .description("Upcoming work from your Notion database.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

@main
struct NotionistWidgetBundle: WidgetBundle {
    var body: some Widget { NotionistWidget() }
}
