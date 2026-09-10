import Foundation

struct AppSettings: Codable, Equatable {
    var token: String
    var source: String
    var title: String

    init(token: String = "", source: String = "", title: String = "My Notion Tasks") {
        self.token = token
        self.source = source
        self.title = title
    }

    var normalized: AppSettings {
        AppSettings(
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            source: NotionIdentifier.clean(source),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "My Notion Tasks"
                : title.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    var isConfigured: Bool {
        !normalized.token.isEmpty && !normalized.source.isEmpty
    }
}

enum AppSettingsRepository {
    static func load() -> AppSettings {
        guard
            let data = try? Data(contentsOf: settingsURL),
            let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }

        return settings.normalized
    }

    static func save(_ settings: AppSettings) {
        let normalized = settings.normalized
        guard let data = try? JSONEncoder().encode(normalized) else { return }
        write(data, to: settingsURL)
        if let widgetSettingsURL {
            write(data, to: widgetSettingsURL)
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: settingsURL)
        if let widgetSettingsURL {
            try? FileManager.default.removeItem(at: widgetSettingsURL)
        }
    }

    private static var directoryURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notionist", isDirectory: true)
    }

    private static var settingsURL: URL {
        directoryURL.appendingPathComponent("settings.json")
    }

    /// Widget extensions are sandboxed on macOS. The non-sandboxed host app
    /// mirrors its settings into the extension's container so ad-hoc builds do
    /// not need a provisioned App Group.
    private static var widgetSettingsURL: URL? {
        guard Bundle.main.bundleIdentifier == "com.notionistwidget.app" else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.notionistwidget.app.widget/Data/Library/Application Support/Notionist/settings.json")
    }

    private static func write(_ data: Data, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Best-effort persistence; callers cannot recover from sandbox or permission errors.
        }
    }
}

enum NotionIdentifier {
    /// Accepts an ID copied from Notion or a regular Notion database URL.
    static func clean(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let expression = "(?i)[0-9a-f]{32}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
        guard let range = trimmed.range(of: expression, options: .regularExpression) else {
            return trimmed
        }
        return String(trimmed[range])
    }
}

enum NotionistWidgetKind {
    static let value = "NotionistWidget"
}
