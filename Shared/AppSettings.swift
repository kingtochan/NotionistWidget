import Foundation

struct AppSettings: Codable, Equatable {
    static let defaultTitle = "My Notion Tasks"

    var token: String
    var source: String
    var title: String
    var hideCompleted: Bool

    init(token: String = "", source: String = "", title: String = AppSettings.defaultTitle, hideCompleted: Bool = true) {
        self.token = token
        self.source = source
        self.title = title
        self.hideCompleted = hideCompleted
    }

    // Older settings files have no `hideCompleted` key.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decodeIfPresent(String.self, forKey: .token) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? Self.defaultTitle
        hideCompleted = try container.decodeIfPresent(Bool.self, forKey: .hideCompleted) ?? true
    }

    var normalized: AppSettings {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppSettings(
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            source: NotionIdentifier.clean(source),
            title: trimmedTitle.isEmpty ? Self.defaultTitle : trimmedTitle,
            hideCompleted: hideCompleted
        )
    }

    var isConfigured: Bool {
        let value = normalized
        return !value.token.isEmpty && NotionIdentifier.id(in: value.source) != nil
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
    private static let pattern = "(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{32}"

    /// Returns the first Notion ID (dashed or compact) found in a URL or raw ID.
    static func id(in input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: pattern, options: .regularExpression) else { return nil }
        return String(trimmed[range])
    }

    /// Accepts an ID copied from Notion or a regular Notion database URL.
    /// Strips query strings first so a `?v=<view id>` is never mistaken for the database.
    static func clean(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withoutQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
        return id(in: withoutQuery) ?? id(in: trimmed) ?? trimmed
    }
}

enum NotionistWidgetKind {
    static let value = "NotionistWidget"
}
