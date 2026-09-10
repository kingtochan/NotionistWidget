import SwiftUI
import WidgetKit

@main
struct NotionistWidgetApp: App {
    @StateObject private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup("Notionist") {
            AppView()
                .environmentObject(settings)
        }
        .defaultSize(width: 760, height: 560)
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var value = AppSettingsRepository.load()
    @Published private(set) var revision = UUID()

    func save(_ settings: AppSettings) {
        value = settings.normalized
        AppSettingsRepository.save(value)
        revision = UUID()
        WidgetCenter.shared.reloadTimelines(ofKind: NotionistWidgetKind.value)
    }

    func clear() {
        AppSettingsRepository.clear()
        value = AppSettings()
        revision = UUID()
        WidgetCenter.shared.reloadTimelines(ofKind: NotionistWidgetKind.value)
    }
}

private enum AppSection: Hashable {
    case tasks
    case settings
}

struct AppView: View {
    @State private var section: AppSection = .tasks

    var body: some View {
        TabView(selection: $section) {
            DashboardView(showSettings: { section = .settings })
                .tabItem { Label("Tasks", systemImage: "checklist") }
                .tag(AppSection.tasks)

            SettingsView(didSave: { section = .tasks })
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppSection.settings)
        }
        .padding(20)
        .onOpenURL { _ in
            section = .settings
        }
    }
}

@MainActor
final class TaskListViewModel: ObservableObject {
    enum State {
        case idle
        case loading
        case loaded([TimelineItem], Date)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    func load(using settings: AppSettings) async {
        guard settings.isConfigured else {
            state = .idle
            return
        }

        state = .loading
        do {
            let items = try await NotionService().fetchTimelineItems(settings: settings)
            state = .loaded(items, Date())
        } catch {
            state = .failed(error.userMessage)
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model = TaskListViewModel()
    let showSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            if !settings.value.isConfigured {
                WelcomeView(showSettings: showSettings)
            } else {
                taskContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: settings.revision) {
            await model.load(using: settings.value)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            HStack(spacing: 12) {
                Image(systemName: "checklist")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.value.title)
                        .font(.title.bold())
                    Text("Your upcoming Notion work, in one place.")
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if settings.value.isConfigured {
                Button {
                    Task { await model.load(using: settings.value) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
    }

    @ViewBuilder
    private var taskContent: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView("Loading tasks…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            ContentUnavailableView(
                "Couldn’t load your tasks",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .loaded(items, date):
            if items.isEmpty {
                ContentUnavailableView(
                    "No tasks found",
                    systemImage: "tray",
                    description: Text("The connected source does not contain any readable rows yet.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(items.count) item\(items.count == 1 ? "" : "s")")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("Updated \(date, style: .relative)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    List(items) { item in
                        TaskRow(item: item)
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }
        }
    }

    private var isLoading: Bool {
        if case .loading = model.state { return true }
        return false
    }
}

struct WelcomeView: View {
    let showSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "sparkles")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            Text("Connect Notion once, then just use the app.")
                .font(.title2.bold())
            Text("Paste your integration token and the database URL. Notionist discovers the source automatically and keeps both this app and its desktop widget current.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Connect Notion", action: showSettings)
                .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct TaskRow: View {
    let item: TimelineItem

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.date.map(isOverdue(_:)) == true ? Color.orange : Color.accentColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.body.weight(.medium))
                Text(metadata)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    private var metadata: String {
        [item.date.map(shortDate), item.status]
            .compactMap { $0 }
            .joined(separator: "  •  ")
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private func isOverdue(_ date: Date) -> Bool {
        date < Calendar.current.startOfDay(for: .now)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var draft = AppSettings()
    @State private var loadedDraft = false
    let didSave: () -> Void

    var body: some View {
        Form {
            Section("Notion connection") {
                SecureField("Integration token", text: $draft.token)
                TextField("Database or data source URL / ID", text: $draft.source)
                Text("Share the database with your integration in Notion, then paste the database URL or ID here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Display") {
                TextField("List title", text: $draft.title)
            }

            Section {
                HStack {
                    Button("Save and refresh") {
                        settings.save(draft)
                        draft = settings.value
                        didSave()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Clear connection", role: .destructive) {
                        settings.clear()
                        draft = AppSettings()
                    }
                    .disabled(!settings.value.isConfigured)
                }
            }

            Section("Before you connect") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Create an internal integration in Notion.")
                    Text("2. Open your database’s Connections menu and add that integration.")
                    Text("3. Paste the token and database URL above.")
                    Link("Open Notion integrations", destination: URL(string: "https://www.notion.so/my-integrations")!)
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            guard !loadedDraft else { return }
            draft = settings.value
            loadedDraft = true
        }
    }
}
