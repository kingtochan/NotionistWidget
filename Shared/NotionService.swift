import Foundation

struct NotionService {
    private static let apiVersion = "2025-09-03"

    enum ServiceError: LocalizedError {
        case invalidSource
        case missingDataSource
        case invalidResponse(statusCode: Int, message: String?)
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .invalidSource:
                return "Enter a valid Notion database URL, data source URL, or ID."
            case .missingDataSource:
                return "This database does not contain a usable data source."
            case let .invalidResponse(statusCode, message):
                let detail = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return detail.isEmpty ? "Notion returned HTTP \(statusCode)." : "Notion: \(detail)"
            case .invalidPayload:
                return "Notion returned data that Notionist could not read."
            }
        }
    }

    func fetchTimelineItems(settings: AppSettings) async throws -> [TimelineItem] {
        let settings = settings.normalized
        guard settings.isConfigured else { throw ServiceError.invalidSource }

        let dataSourceID = try await resolveDataSourceID(
            from: settings.source,
            token: settings.token
        )
        return try await queryDataSource(id: dataSourceID, token: settings.token)
    }

    private func resolveDataSourceID(from source: String, token: String) async throws -> String {
        let identifier = NotionIdentifier.clean(source)
        guard identifier.range(of: "(?i)^[0-9a-f-]{32,36}$", options: .regularExpression) != nil else {
            throw ServiceError.invalidSource
        }

        do {
            let data = try await request(path: "databases/\(identifier)", method: "GET", token: token)
            let database = try JSONDecoder().decode(NotionDatabase.self, from: data)
            guard let source = database.dataSources.first?.id, !source.isEmpty else {
                throw ServiceError.missingDataSource
            }
            return source
        } catch let error as ServiceError {
            guard case .invalidResponse(statusCode: 404, message: _) = error else { throw error }
            // A copied data-source ID is also accepted; it cannot be retrieved as a database.
            return identifier
        }
    }

    private func queryDataSource(id: String, token: String) async throws -> [TimelineItem] {
        let body = try JSONEncoder().encode(NotionQueryRequest(pageSize: 100))
        let data = try await request(
            path: "data_sources/\(id)/query",
            method: "POST",
            body: body,
            token: token
        )
        let response = try JSONDecoder().decode(NotionQueryResponse.self, from: data)

        return response.results.compactMap { page in
            let title = page.properties.preferredTitleText() ?? "Untitled"
            let date = page.properties.preferredDateStart().flatMap(Self.parseNotionDate)
            return TimelineItem(
                id: page.id,
                name: title,
                date: date,
                status: page.properties.preferredStatusName()
            )
        }
        .sorted(by: Self.compareTimelineItems)
    }

    private func request(path: String, method: String, body: Data? = nil, token: String) async throws -> Data {
        guard let url = URL(string: "https://api.notion.com/v1/\(path)") else {
            throw ServiceError.invalidSource
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ServiceError.invalidPayload }
        guard (200 ... 299).contains(response.statusCode) else {
            let apiError = try? JSONDecoder().decode(NotionAPIError.self, from: data)
            throw ServiceError.invalidResponse(statusCode: response.statusCode, message: apiError?.message)
        }
        return data
    }

    /// Dated rows first (chronological); undated rows last (by name).
    private static func compareTimelineItems(_ lhs: TimelineItem, _ rhs: TimelineItem) -> Bool {
        switch (lhs.date, rhs.date) {
        case let (left?, right?): return left < right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func parseNotionDate(_ raw: String) -> Date? {
        if let date = isoDateTimeFractional.date(from: raw) { return date }
        if let date = isoDateTime.date(from: raw) { return date }
        if let date = isoDateOnly.date(from: raw) { return date }
        return calendarDayFormatter.date(from: String(raw.prefix(10)))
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

    private static let isoDateOnly: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }()

    private static let calendarDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

extension Error {
    var userMessage: String {
        (self as? LocalizedError)?.errorDescription ?? localizedDescription
    }
}

private struct NotionDatabase: Decodable {
    let dataSources: [NotionDataSource]

    enum CodingKeys: String, CodingKey {
        case dataSources = "data_sources"
    }
}

private struct NotionDataSource: Decodable {
    let id: String
}

private struct NotionQueryRequest: Encodable {
    let pageSize: Int

    enum CodingKeys: String, CodingKey {
        case pageSize = "page_size"
    }
}

private struct NotionQueryResponse: Decodable {
    let results: [NotionPage]
}

private struct NotionAPIError: Decodable {
    let message: String?
}

private struct NotionPage: Decodable {
    let id: String
    let properties: [String: NotionProperty]
}

private enum NotionProperty: Decodable {
    case title([NotionTitle])
    case date(NotionDate?)
    case select(NotionSelect?)
    case status(NotionSelect?)
    case unsupported

    private enum CodingKeys: String, CodingKey {
        case type, title, date, select, status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "title": self = .title(try container.decode([NotionTitle].self, forKey: .title))
        case "date": self = .date(try container.decodeIfPresent(NotionDate.self, forKey: .date))
        case "select": self = .select(try container.decodeIfPresent(NotionSelect.self, forKey: .select))
        case "status": self = .status(try container.decodeIfPresent(NotionSelect.self, forKey: .status))
        default: self = .unsupported
        }
    }
}

private struct NotionTitle: Decodable {
    let plainText: String

    enum CodingKeys: String, CodingKey { case plainText = "plain_text" }
}

private struct NotionDate: Decodable { let start: String? }
private struct NotionSelect: Decodable { let name: String? }

private extension NotionProperty {
    var titleText: String? {
        guard case let .title(parts) = self else { return nil }
        let text = parts.map(\.plainText).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    var dateStart: String? {
        guard case let .date(value) = self else { return nil }
        return value?.start?.trimmingCharacters(in: .whitespacesAndNewlines)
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
    var isStatusLike: Bool {
        switch self { case .select, .status: return true; default: return false }
    }
}

private extension Dictionary where Key == String, Value == NotionProperty {
    func preferredTitleText() -> String? {
        self["Name"]?.titleText ?? values.first(where: \.isTitle)?.titleText
    }

    func preferredDateStart() -> String? {
        if let exact = self["Date"]?.dateStart, !exact.isEmpty { return exact }
        return values.first(where: \.isDate)?.dateStart
    }

    func preferredStatusName() -> String? {
        if let exact = self["Status"]?.statusName, !exact.isEmpty { return exact }
        return values.first(where: \.isStatusLike)?.statusName
    }
}
