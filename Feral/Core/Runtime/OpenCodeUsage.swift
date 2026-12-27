import Foundation

struct OpenCodeUsageForecast: Equatable, Sendable {
    let percent: Int
    let fraction: Double
    let resetsAt: Date
}

/// OpenCode Go 订阅额度。接口只给百分比，美元换算不在客户端做。
struct OpenCodeUsage: Decodable, Equatable, Sendable {
    struct Window: Decodable, Equatable, Sendable {
        let status: String
        let percent: Double
        /// 单个窗口的重置时间缺失或格式漂移时只隐藏这一行，不拖垮整个响应。
        let resetsAt: Date?

        var clampedPercent: Double { min(max(percent, 0), 100) }
        var fraction: Double { clampedPercent / 100 }

        private enum CodingKeys: String, CodingKey {
            case status
            case percent
            case resetsAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ok"
            // percent 必须存在：缺了就丢掉这一档，而不是伪造 0%。
            percent = try container.decode(Double.self, forKey: .percent)
            if let raw = try container.decodeIfPresent(String.self, forKey: .resetsAt) {
                resetsAt = OpenCodeUsage.date(from: raw)
            } else {
                resetsAt = nil
            }
        }
    }

    let rolling: Window?
    let weekly: Window?
    let monthly: Window?

    private enum CodingKeys: String, CodingKey {
        case rolling
        case weekly
        case monthly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 每档独立解码：某一档字段改名/坏掉只丢这一行，其他档照常显示。
        rolling = try? container.decodeIfPresent(Window.self, forKey: .rolling)
        weekly = try? container.decodeIfPresent(Window.self, forKey: .weekly)
        monthly = try? container.decodeIfPresent(Window.self, forKey: .monthly)
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func date(from string: String) -> Date? {
        fractionalFormatter.date(from: string) ?? plainFormatter.date(from: string)
    }
}

extension OpenCodeUsage {
    private static let forecastCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    func monthlyForecast(at now: Date) -> OpenCodeUsageForecast? {
        guard let monthly else { return nil }
        return Self.monthlyForecast(percent: monthly.percent, resetsAt: monthly.resetsAt, now: now)
    }

    static func monthlyForecast(
        percent: Double,
        resetsAt: Date?,
        now: Date
    ) -> OpenCodeUsageForecast? {
        guard let resetsAt,
              let start = forecastCalendar.date(byAdding: .month, value: -1, to: resetsAt) else {
            return nil
        }
        let total = resetsAt.timeIntervalSince(start)
        let elapsed = now.timeIntervalSince(start)
        guard total > 0, elapsed >= 86_400, elapsed < total else { return nil }

        let projected = max(0, percent) / (elapsed / total)
        guard projected.isFinite, projected < Double(Int.max / 2) else { return nil }
        return OpenCodeUsageForecast(
            percent: Int(projected.rounded()),
            fraction: min(max(projected / 100, 0), 1),
            resetsAt: resetsAt
        )
    }
}

enum OpenCodeUsageError: LocalizedError, Equatable {
    case notSignedIn
    case unauthorized
    case http(Int)
    case invalidResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "登录或保存 API Key 后可查看用量。"
        case .unauthorized: "OpenCode 凭据无效或已过期，请重新登录。"
        case .http(let status): "读取用量失败（HTTP \(status)）。"
        case .invalidResponse: "OpenCode 返回的用量数据看不懂，请稍后再试。"
        case .transport(let message): "读取用量失败：\(message)"
        }
    }
}

/// 读 OpenCode Go 的订阅用量。凭据优先用 OAuth access token，其次手动 API Key。
struct OpenCodeUsageClient: Sendable {
    typealias CredentialProvider = @Sendable () async throws -> String?

    static let endpoint = URL(string: "https://opencode.ai/zen/go/v1/usage")!

    var session: URLSession = .shared
    private let credential: CredentialProvider?

    init(session: URLSession = .shared, credential: CredentialProvider? = nil) {
        self.session = session
        self.credential = credential
    }

    /// 界面入口：自己找凭据。
    func fetch() async throws -> OpenCodeUsage {
        try await fetch(token: try await resolveToken())
    }

    /// 测试入口：凭据由调用方给，不碰钥匙串。
    func fetch(token: String) async throws -> OpenCodeUsage {
        let data = try await requestData(for: Self.endpoint, token: token)
        guard let payload = try? JSONDecoder().decode(Response.self, from: data) else {
            throw OpenCodeUsageError.invalidResponse
        }
        return payload.usage
    }

    private func resolveToken() async throws -> String {
        let token: String?
        if let credential {
            token = try await credential()
        } else {
            token = try await Self.defaultCredential()
        }
        guard let token, !token.isEmpty else {
            throw OpenCodeUsageError.notSignedIn
        }
        return token
    }

    private func requestData(for url: URL, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Feral/0.1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OpenCodeUsageError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OpenCodeUsageError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            break
        case 401, 403:
            throw OpenCodeUsageError.unauthorized
        default:
            throw OpenCodeUsageError.http(http.statusCode)
        }
        return data
    }

    /// 生产默认：OAuth token 优先，其次钥匙串里的手动 Key。
    static func defaultCredential() async throws -> String? {
        try await resolveCredential(
            oauth: { try await OpenCodeAuth.shared.validAccessToken() },
            savedKey: { OpenCodeKeychain.savedKey() }
        )
    }

    /// 凭据顺序抽成纯函数，方便测 OAuth / 手动 Key / 都没有三种情况。
    static func resolveCredential(
        oauth: () async throws -> String?,
        savedKey: () -> String?
    ) async throws -> String? {
        if let token = try await oauth(), !token.isEmpty {
            return token
        }
        if let key = savedKey(), !key.isEmpty {
            return key
        }
        return nil
    }

    private struct Response: Decodable {
        let usage: OpenCodeUsage
    }
}
