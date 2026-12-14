import Foundation

struct NotionService {
    private static let apiVersion = "2025-09-03"
    /// Upper bound on pagination so a huge database can't stall the widget.
    private static let maxPages = 10

    struct Connection {
        let dataSourceID: String
        let name: String?
    }

    enum ServiceError: LocalizedError {
        case missingToken
        case invalidSource
        case missingDataSource
        case unauthorized
        case notFound
        case rateLimited
        case offline
        case invalidResponse(statusCode: Int, message: String?)
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .missingToken:
                return "Paste your Notion integration secret."
            case .invalidSource:
                return "That link doesn’t contain a Notion database ID. In Notion, open the database and choose ••• → Copy link."
            case .missingDataSource:
                return "This database doesn’t contain a usable data source."
            case .unauthorized:
                return "Notion rejected the integration secret. Copy it again from notion.so/my-integrations."
            case .notFound:
                return "Notion can’t see that database. Open it in Notion, choose ••• → Connections, and add your integration."
            case .rateLimited:
                return "Notion is rate-limiting requests. Try again in a minute."
            case .offline:
                return "You appear to be offline."
            case let .invalidResponse(statusCode, message):
                let detail = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return detail.isEmpty ? "Notion returned HTTP \(statusCode)." : "Notion: \(detail)"
            case .invalidPayload:
                return "Notion returned data that Notionist could not read."
            }
        }
    }

    // MARK: Public API

    /// Verifies the token and source can actually be queried, returning the data source and its name.
    func connect(settings: AppSettings) async throws -> Connection {
        let settings = settings.normalized
        let connection = try await resolve(settings: settings)
        let probe = try JSONEncoder().encode(NotionQueryRequest(pageSize: 1, startCursor: nil))
        _ = try await request(path: "data_sources/\(connection.dataSourceID)/query", method: "POST", body: probe, token: settings.token)
        return connection
    }

    func fetchTimelineItems(settings: AppSettings) async throws -> [TimelineItem] {
        let settings = settings.normalized
        let connection = try await resolve(settings: settings)
        return try await queryDataSource(
            id: connection.dataSourceID,
            token: settings.token,
            hideCompleted: settings.hideCompleted
        )
    }

    // MARK: Requests

    private func resolve(settings: AppSettings) async throws -> Connection {
        guard !settings.token.isEmpty else { throw ServiceError.missingToken }
        guard let identifier = NotionIdentifier.id(in: settings.source) else { throw ServiceError.invalidSource }

        do {
            let database: NotionDatabase = try await get("databases/\(identifier)", token: settings.token)
            guard let source = database.dataSources?.first?.id, !source.isEmpty else {
                throw ServiceError.missingDataSource
            }
            return Connection(dataSourceID: source, name: database.title?.plainText)
        } catch ServiceError.notFound {
            // A copied data-source ID is also accepted; it cannot be retrieved as a
            // database. The name lookup is best-effort; the query itself is the real check.
            let source: NotionDataSourceObject? = try? await get("data_sources/\(identifier)", token: settings.token)
            return Connection(dataSourceID: identifier, name: source?.title?.plainText)
        }
    }

    private func queryDataSource(id: String, token: String, hideCompleted: Bool) async throws -> [TimelineItem] {
        var pages: [NotionPage] = []
        var cursor: String?

        for _ in 0 ..< Self.maxPages {
            let body = try JSONEncoder().encode(NotionQueryRequest(pageSize: 100, startCursor: cursor))
            let data = try await request(path: "data_sources/\(id)/query", method: "POST", body: body, token: token)
            let response: NotionQueryResponse = try decode(data)
            pages += response.results
            guard response.hasMore == true, let next = response.nextCursor else { break }
            cursor = next
        }

        return pages.compactMap { page -> TimelineItem? in
            let properties = page.properties
            if hideCompleted, properties.isCompleted() { return nil }

            let rawDate = properties.preferredDateStart()
            return TimelineItem(
                id: page.id,
                name: properties.preferredTitleText() ?? "Untitled",
                date: rawDate.flatMap(Self.parseNotionDate),
                hasTime: (rawDate?.count ?? 0) > 10,
                status: properties.preferredStatusName(),
                url: page.url.flatMap(URL.init(string:))
            )
        }
        .sorted(by: Self.compareTimelineItems)
    }

    private func get<T: Decodable>(_ path: String, token: String) async throws -> T {
        try decode(try await request(path: path, method: "GET", token: token))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ServiceError.invalidPayload
        }
    }

    private func request(path: String, method: String, body: Data? = nil, token: String) async throws -> Data {
        guard let url = URL(string: "https://api.notion.com/v1/\(path)") else {
            throw ServiceError.invalidSource
        }

        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .timedOut].contains(error.code) {
            throw ServiceError.offline
        }

        guard let http = response as? HTTPURLResponse else { throw ServiceError.invalidPayload }
        switch http.statusCode {
        case 200 ... 299: return data
        case 401: throw ServiceError.unauthorized
        case 404: throw ServiceError.notFound
        case 429: throw ServiceError.rateLimited
        default:
            let apiError = try? JSONDecoder().decode(NotionAPIError.self, from: data)
            throw ServiceError.invalidResponse(statusCode: http.statusCode, message: apiError?.message)
        }
    }

    // MARK: Sorting & dates

    /// Dated rows first (chronological); undated rows last (by name).
    private static func compareTimelineItems(_ lhs: TimelineItem, _ rhs: TimelineItem) -> Bool {
        switch (lhs.date, rhs.date) {
        case let (left?, right?):
            return left == right
                ? lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                : left < right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func parseNotionDate(_ raw: String) -> Date? {
        if raw.count > 10 {
            if let date = isoDateTimeFractional.date(from: raw) { return date }
            if let date = isoDateTime.date(from: raw) { return date }
        }
        // Date-only values are calendar days in the user's time zone, not UTC midnight.
        let parts = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static let isoDateTimeFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoDateTime: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

extension Error {
    var userMessage: String {
        (self as? LocalizedError)?.errorDescription ?? localizedDescription
    }
}

// MARK: - Payloads

private struct NotionDatabase: Decodable {
    let dataSources: [NotionDataSource]?
    let title: [NotionRichText]?

    enum CodingKeys: String, CodingKey {
        case dataSources = "data_sources"
        case title
    }
}

private struct NotionDataSource: Decodable {
    let id: String
}

private struct NotionDataSourceObject: Decodable {
    let id: String
    let title: [NotionRichText]?
}

private struct NotionQueryRequest: Encodable {
    let pageSize: Int
    let startCursor: String?

    enum CodingKeys: String, CodingKey {
        case pageSize = "page_size"
        case startCursor = "start_cursor"
    }
}

private struct NotionQueryResponse: Decodable {
    let results: [NotionPage]
    let hasMore: Bool?
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case results
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }
}

private struct NotionAPIError: Decodable {
    let message: String?
}

private struct NotionPage: Decodable {
    let id: String
    let url: String?
    let properties: [String: NotionProperty]
}

private enum NotionProperty: Decodable {
    case title([NotionRichText])
    case date(NotionDate?)
    case select(NotionSelect?)
    case status(NotionSelect?)
    case checkbox(Bool)
    case unsupported

    private enum CodingKeys: String, CodingKey {
        case type, title, date, select, status, checkbox
    }

    /// Never throws: one odd property must not break decoding of the whole page.
    init(from decoder: Decoder) throws {
        guard
            let container = try? decoder.container(keyedBy: CodingKeys.self),
            let type = try? container.decode(String.self, forKey: .type)
        else {
            self = .unsupported
            return
        }

        switch type {
        case "title":
            self = .title((try? container.decode([NotionRichText].self, forKey: .title)) ?? [])
        case "date":
            self = .date(try? container.decodeIfPresent(NotionDate.self, forKey: .date))
        case "select":
            self = .select(try? container.decodeIfPresent(NotionSelect.self, forKey: .select))
        case "status":
            self = .status(try? container.decodeIfPresent(NotionSelect.self, forKey: .status))
        case "checkbox":
            self = .checkbox((try? container.decode(Bool.self, forKey: .checkbox)) ?? false)
        default:
            self = .unsupported
        }
    }
}

private struct NotionRichText: Decodable {
    let plainText: String

    enum CodingKeys: String, CodingKey { case plainText = "plain_text" }
}

private extension Array where Element == NotionRichText {
    var plainText: String? {
        let text = map(\.plainText).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

private struct NotionDate: Decodable { let start: String? }
private struct NotionSelect: Decodable { let name: String? }

private extension NotionProperty {
    var titleText: String? {
        guard case let .title(parts) = self else { return nil }
        return parts.plainText
    }

    var dateStart: String? {
        guard case let .date(value) = self else { return nil }
        let trimmed = value?.start?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var statusName: String? {
        let name: String?
        switch self {
        case let .select(value): name = value?.name
        case let .status(value): name = value?.name
        default: name = nil
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var isTitle: Bool { if case .title = self { return true }; return false }
    var isDate: Bool { if case .date = self { return true }; return false }
    var isStatus: Bool { if case .status = self { return true }; return false }
    var isSelect: Bool { if case .select = self { return true }; return false }
}

private extension Dictionary where Key == String, Value == NotionProperty {
    /// Sorted keys keep fallback choices stable between refreshes.
    private var orderedValues: [NotionProperty] {
        keys.sorted().compactMap { self[$0] }
    }

    func preferredTitleText() -> String? {
        self["Name"]?.titleText ?? orderedValues.first(where: \.isTitle)?.titleText
    }

    func preferredDateStart() -> String? {
        for key in ["Date", "Due", "Due Date", "Deadline"] {
            if let value = self[key]?.dateStart { return value }
        }
        return orderedValues.first(where: { $0.isDate && $0.dateStart != nil })?.dateStart
    }

    func preferredStatusName() -> String? {
        if let exact = self["Status"]?.statusName { return exact }
        // Prefer a real Status property over any arbitrary Select (e.g. "Priority").
        return orderedValues.first(where: \.isStatus)?.statusName
            ?? orderedValues.first(where: \.isSelect)?.statusName
    }

    func isCompleted() -> Bool {
        let checkboxNames: Set = ["done", "complete", "completed", "finished"]
        for (key, value) in self {
            if case .checkbox(true) = value, checkboxNames.contains(key.lowercased()) { return true }
        }
        guard let status = preferredStatusName()?.lowercased() else { return false }
        let doneWords = ["done", "complete", "completed", "finished", "closed", "resolved",
                         "shipped", "archived", "cancelled", "canceled", "won't do", "wont do"]
        let words = status.components(separatedBy: CharacterSet.alphanumerics.union(["'"]).inverted)
            .filter { !$0.isEmpty }
        let joined = words.joined(separator: " ")
        if words.first == "not" { return false } // "Not done", "Not started"
        return doneWords.contains(where: { joined == $0 || joined.hasPrefix($0 + " ") })
    }
}
