import AppKit
import SwiftUI
import WidgetKit

@main
struct NotionistWidgetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = SettingsStore()

    var body: some Scene {
        // A single `Window` (not `WindowGroup`) so widget taps reuse the
        // existing window instead of spawning a new one each time.
        Window("Notionist", id: "main") {
            RootView()
                .environmentObject(settings)
                .frame(minWidth: 440, minHeight: 520)
        }
        .defaultSize(width: 540, height: 700)
        .windowToolbarStyle(.unified)

        Settings {
            SettingsWindow()
                .environmentObject(settings)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - State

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

@MainActor
final class TaskListViewModel: ObservableObject {
    @Published private(set) var items: [TimelineItem] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var currentLoad = UUID()
    private var loadedSource: String?

    func load(using settings: AppSettings, reloadWidget: Bool = false) async {
        guard settings.isConfigured else {
            items = []
            lastUpdated = nil
            errorMessage = nil
            loadedSource = nil
            return
        }

        if loadedSource != settings.source {
            // Don't show the previous database's rows while a new one loads.
            items = []
            lastUpdated = nil
        }

        let loadID = UUID()
        currentLoad = loadID
        isLoading = true
        errorMessage = nil

        defer { if currentLoad == loadID { isLoading = false } }
        do {
            let result = try await NotionService().fetchTimelineItems(settings: settings)
            guard currentLoad == loadID else { return }
            items = result
            lastUpdated = .now
            loadedSource = settings.source
        } catch {
            guard currentLoad == loadID, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            errorMessage = error.userMessage
        }

        if reloadWidget {
            WidgetCenter.shared.reloadTimelines(ofKind: NotionistWidgetKind.value)
        }
    }
}

// MARK: - Root

struct RootView: View {
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model = TaskListViewModel()
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack {
            AmbientBackground()
                .ignoresSafeArea()

            if settings.value.isConfigured {
                DashboardView(model: model)
            } else {
                OnboardingView()
            }
        }
        .navigationTitle(settings.value.isConfigured ? settings.value.title : "Notionist")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await model.load(using: settings.value, reloadWidget: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r")
                .help("Refresh tasks and widget (⌘R)")
                .disabled(!settings.value.isConfigured || model.isLoading)

                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Connection settings (⌘,)")
            }
        }
        .task(id: settings.revision) {
            await model.load(using: settings.value)
        }
        .onOpenURL { url in
            if url.host == "settings" {
                openSettings()
            } else if settings.value.isConfigured {
                Task { await model.load(using: settings.value) }
            }
        }
    }

    private var subtitle: String {
        guard settings.value.isConfigured else { return "" }
        if model.isLoading { return "Refreshing…" }
        guard let updated = model.lastUpdated else { return "" }
        let count = model.items.actionable().count
        let tasks = "\(count) open task\(count == 1 ? "" : "s")"
        return "\(tasks) · Updated \(updated.formatted(date: .omitted, time: .shortened))"
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject var model: TaskListViewModel

    var body: some View {
        if model.items.isEmpty {
            emptyState
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TimelineView(.everyMinute) { context in
                let groups = model.items.grouped(now: context.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if let error = model.errorMessage {
                            ErrorBanner(message: error) {
                                Task { await model.load(using: settings.value) }
                            }
                        }

                        SummaryStrip(groups: groups)

                        ForEach(groups) { group in
                            TaskSection(group: group, now: context.date)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isLoading || (model.lastUpdated == nil && model.errorMessage == nil) {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("Loading your tasks…")
                    .foregroundStyle(.secondary)
            }
        } else if let error = model.errorMessage {
            StateCard(
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange,
                title: "Couldn’t load your tasks",
                message: error
            ) {
                HStack(spacing: 10) {
                    SettingsLink { Text("Check Settings") }
                        .glassButton()
                    Button("Try Again") {
                        Task { await model.load(using: settings.value) }
                    }
                    .glassButton(prominent: true)
                }
            }
        } else {
            StateCard(
                systemImage: "checkmark.circle.fill",
                tint: .green,
                title: "All clear",
                message: settings.value.hideCompleted
                    ? "No open tasks in this database. Completed tasks are hidden."
                    : "This database doesn’t have any rows yet."
            ) { EmptyView() }
        }
    }
}

private struct SummaryStrip: View {
    let groups: [TaskGroup]

    private func count(_ buckets: TaskBucket...) -> Int {
        groups.filter { buckets.contains($0.bucket) }.reduce(0) { $0 + $1.items.count }
    }

    var body: some View {
        GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                SummaryChip(title: "Overdue", value: count(.overdue), systemImage: "exclamationmark.circle.fill", tint: .orange)
                SummaryChip(title: "Today", value: count(.today), systemImage: "star.circle.fill", tint: .accentColor)
                SummaryChip(title: "This Week", value: count(.tomorrow, .thisWeek), systemImage: "calendar", tint: .teal)
            }
        }
    }
}

private struct SummaryChip: View {
    let title: String
    let value: Int
    let systemImage: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(value > 0 ? tint : .secondary)
            Text("\(value)")
                .font(.system(.title, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 20, tint: value > 0 ? tint : nil)
    }
}

private struct TaskSection: View {
    let group: TaskGroup
    let now: Date
    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: group.bucket.systemImage)
                        .foregroundStyle(group.bucket.tint)
                    Text(group.bucket.title)
                        .font(.headline)
                    Text("\(group.items.count)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().padding(.leading, 34)
                        }
                        TaskRow(item: item, bucket: group.bucket, now: now)
                    }
                }
                .padding(.vertical, 4)
                .glassCard(cornerRadius: 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear {
            if group.bucket == .earlier { isExpanded = false }
        }
    }
}

private struct TaskRow: View {
    let item: TimelineItem
    let bucket: TaskBucket
    let now: Date
    @Environment(\.openURL) private var openURL
    @State private var isHovering = false

    var body: some View {
        Button {
            if let url = item.url { openURL(url) }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .strokeBorder(bucket.tint, lineWidth: 1.8)
                    .background(Circle().fill(bucket.tint.opacity(bucket == .overdue ? 0.25 : 0.08)))
                    .frame(width: 14, height: 14)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(bucket == .earlier ? .secondary : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let status = item.status {
                        StatusPill(status: status)
                    }
                }

                Spacer(minLength: 8)

                if let label = item.dateLabel(now: now) {
                    Text(label)
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(bucket == .overdue ? Color.orange : Color.secondary)
                }

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(isHovering && item.url != nil ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.06 : 0))
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(item.url == nil ? item.name : "Open “\(item.name)” in Notion")
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

private struct StatusPill: View {
    let status: String

    var body: some View {
        let color = StatusPalette.color(for: status)
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(status)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

private struct ErrorBanner: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Retry", action: retry)
                .glassButton()
        }
        .padding(12)
        .glassCard(cornerRadius: 16, tint: .orange)
    }
}

private struct StateCard<Actions: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
            Text(title)
                .font(.title2.bold())
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            actions
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: 420)
        .glassCard(cornerRadius: 28)
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 12) {
                    Image(systemName: "checklist")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 76, height: 76)
                        .glassCard(cornerRadius: 38, tint: .accentColor)
                    Text("Connect your Notion tasks")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                    Text("Three quick steps. Your secret stays on this Mac.")
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                ConnectionForm(mode: .onboarding)
                    .padding(24)
                    .glassCard(cornerRadius: 28)
            }
            .padding(28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Settings

struct SettingsWindow: View {
    var body: some View {
        ZStack {
            AmbientBackground().ignoresSafeArea()
            ScrollView {
                ConnectionForm(mode: .settings)
                    .padding(22)
                    .glassCard(cornerRadius: 24)
                    .padding(20)
            }
        }
        .frame(width: 520, height: 640)
    }
}

struct ConnectionForm: View {
    enum Mode { case onboarding, settings }

    private enum Phase: Equatable {
        case idle
        case testing
        case connected(String)
        case failed(String)
    }

    let mode: Mode

    @EnvironmentObject private var settings: SettingsStore
    @State private var draft = AppSettings()
    @State private var loadedDraft = false
    @State private var phase: Phase = .idle
    @State private var showOptions = false
    @State private var confirmDisconnect = false

    private static let integrationsURL = URL(string: "https://www.notion.so/profile/integrations")!

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if mode == .settings {
                HStack {
                    Label("Notion Connection", systemImage: "link")
                        .font(.title3.bold())
                    Spacer()
                    if settings.value.isConfigured {
                        Label("Saved", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }

            SetupStep(
                number: 1,
                title: "Create an integration",
                detail: "Choose New integration, give it any name, then copy the Internal Integration Secret.",
                isDone: !draft.token.isEmpty
            ) {
                Link(destination: Self.integrationsURL) {
                    Label("Open Notion Integrations", systemImage: "arrow.up.right.square")
                }
                .glassButton()
            }

            SetupStep(
                number: 2,
                title: "Paste the secret",
                detail: nil,
                isDone: tokenLooksValid
            ) {
                PasteField(placeholder: "ntn_…", text: $draft.token, secure: true)
                if !draft.token.isEmpty && !tokenLooksValid {
                    Hint("Integration secrets usually start with “ntn_” or “secret_”.", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
            }

            SetupStep(
                number: 3,
                title: "Share & paste your database link",
                detail: "In Notion, open the database → ••• → Connections → add your integration. Then ••• → Copy link.",
                isDone: detectedID != nil
            ) {
                PasteField(placeholder: "https://www.notion.so/…", text: $draft.source, secure: false)
                if !draft.source.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let id = detectedID {
                        Hint("Found database ID \(id.prefix(8))…", systemImage: "checkmark.circle.fill", tint: .green)
                    } else {
                        Hint("No database ID in this link. Copy the link from the database itself, not a page.", systemImage: "xmark.circle.fill", tint: .red)
                    }
                }
            }

            if mode == .settings {
                Divider()
                options
            } else {
                DisclosureGroup("Options", isExpanded: $showOptions) {
                    options.padding(.top, 10)
                }
                .font(.callout)
            }

            footer
        }
        .onAppear {
            guard !loadedDraft else { return }
            draft = settings.value
            loadedDraft = true
        }
        .onChange(of: settings.revision) {
            draft = settings.value
        }
        .onChange(of: draft) {
            if case .failed = phase { phase = .idle }
        }
        .confirmationDialog("Disconnect from Notion?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) {
                settings.clear()
                phase = .idle
            }
        } message: {
            Text("Your integration secret will be removed from this Mac and the widget will stop updating.")
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("List title") {
                TextField("Uses the database name", text: $draft.title)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
            }
            Toggle("Hide completed tasks", isOn: $draft.hideCompleted)
                .toggleStyle(.switch)
        }
        .font(.callout)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case let .connected(name):
                Hint("Connected to “\(name)”. Your widget will update shortly.", systemImage: "checkmark.seal.fill", tint: .green)
            case let .failed(message):
                Hint(message, systemImage: "exclamationmark.octagon.fill", tint: .red)
            default:
                EmptyView()
            }

            HStack(spacing: 10) {
                if mode == .settings && settings.value.isConfigured {
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                        .glassButton()
                }
                Spacer()
                Button(action: connect) {
                    HStack(spacing: 6) {
                        if phase == .testing {
                            ProgressView().controlSize(.small)
                        }
                        Text(phase == .testing ? "Connecting…" : (mode == .onboarding ? "Connect" : "Save & Reconnect"))
                    }
                    .frame(minWidth: 110)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!canConnect)
            }
        }
    }

    private var detectedID: String? { NotionIdentifier.id(in: draft.source) }

    private var tokenLooksValid: Bool {
        let token = draft.token.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.hasPrefix("ntn_") || token.hasPrefix("secret_")
    }

    private var canConnect: Bool {
        phase != .testing
            && !draft.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && detectedID != nil
    }

    private func connect() {
        let candidate = draft.normalized
        phase = .testing
        Task {
            do {
                let connection = try await NotionService().connect(settings: candidate)
                var saved = candidate
                if saved.title == AppSettings.defaultTitle || draft.title.trimmingCharacters(in: .whitespaces).isEmpty,
                   let name = connection.name, !name.isEmpty {
                    saved.title = name
                }
                settings.save(saved)
                draft = settings.value
                phase = .connected(connection.name ?? "your database")
            } catch {
                phase = .failed(error.userMessage)
            }
        }
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let detail: String?
    let isDone: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(isDone ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.15))
                if isDone {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                } else {
                    Text("\(number)")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 28, height: 28)
            .animation(.snappy, value: isDone)

            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.headline)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
        }
    }
}

private struct PasteField: View {
    let placeholder: String
    @Binding var text: String
    let secure: Bool
    @State private var reveal = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if secure && !reveal {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .autocorrectionDisabled()

            if secure {
                Button {
                    reveal.toggle()
                } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }
                .glassButton()
                .help(reveal ? "Hide" : "Show")
            }

            Button {
                if let value = NSPasteboard.general.string(forType: .string) {
                    text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
            .glassButton()
            .help("Paste from clipboard")
        }
    }
}

private struct Hint: View {
    let text: String
    let systemImage: String
    let tint: Color

    init(_ text: String, systemImage: String, tint: Color) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Liquid Glass helpers

/// Soft colour field behind the glass so it has something to refract.
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let strength = colorScheme == .dark ? 0.32 : 0.22
        GeometryReader { proxy in
            let size = max(proxy.size.width, proxy.size.height)
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                Circle()
                    .fill(Color.accentColor.opacity(strength))
                    .frame(width: size * 0.7)
                    .offset(x: -proxy.size.width * 0.35, y: -proxy.size.height * 0.35)
                Circle()
                    .fill(Color.purple.opacity(strength * 0.8))
                    .frame(width: size * 0.6)
                    .offset(x: proxy.size.width * 0.4, y: -proxy.size.height * 0.05)
                Circle()
                    .fill(Color.teal.opacity(strength * 0.7))
                    .frame(width: size * 0.6)
                    .offset(x: -proxy.size.width * 0.1, y: proxy.size.height * 0.45)
            }
            .blur(radius: 90)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}

/// Wraps content in a `GlassEffectContainer` on macOS 26+ so neighbouring
/// glass shapes blend; a plain container on earlier systems.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// Liquid Glass on macOS 26+, translucent material on macOS 14–15.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0.opacity(0.12)) } ?? .regular
            self.glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            self
                .background {
                    shape.fill(.regularMaterial)
                    if let tint { shape.fill(tint.opacity(0.08)) }
                }
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
        }
    }

    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}
