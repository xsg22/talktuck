import Foundation

private final class TalkTuckMembershipNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Authenticated transport for the membership routes. Session identity is
/// captured before each request and checked again before any result is used.
@MainActor final class TalkTuckMembershipTransport {
    typealias Session = (server: URL, token: String, userId: UUID)
    enum TransportError: Error { case loginRequired, accountChanged, invalidServer, invalidRoute, server(Int), invalidResponse }
    private let login: @MainActor () -> Session?
    private let session: URLSession
    private let delegate = TalkTuckMembershipNoRedirect()
    private static let postPaths: Set<String> = ["v2/me/apple-purchase-binding", "v2/me/apple-topups", "v2/me/apple-subscriptions", "v2/ai/text", "v2/asr/operations", "v1/uploads/sign"]

    init(login: @escaping @MainActor () -> Session?) {
        self.login = login
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil; config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    func post(_ path: String, body: [String: String]) async throws -> Data {
        try await request(path, method: "POST", body: JSONEncoder().encode(body))
    }
    func postJSON<Body: Encodable>(_ path: String, body: Body) async throws -> Data {
        try await request(path, method: "POST", body: JSONEncoder().encode(body))
    }
    func get(_ path: String) async throws -> Data {
        try await request(path, method: "GET", body: nil, before: nil)
    }
    func usageEntries(before: Int64?) async throws -> Data {
        guard before == nil || before! > 0 else { throw TransportError.invalidRoute }
        return try await request("v2/me/ai-usage/entries", method: "GET", body: nil, before: before)
    }
    private func request(_ path: String, method: String, body: Data?, before: Int64? = nil) async throws -> Data {
        let components = path.split(separator: "/")
        let operation = components.count == 4 && components[0] == "v2" &&
            ((components[1] == "ai" && components[2] == "text") || (components[1] == "asr" && components[2] == "operations")) && UUID(uuidString: String(components[3])) != nil
        guard (method == "POST" && Self.postPaths.contains(path)) ||
                (method == "GET" && (path == "v2/me/ai-usage" || path == "v2/me/ai-usage/entries" || operation)) else { throw TransportError.invalidRoute }
        guard let current = login() else { throw TransportError.loginRequired }
        guard current.server.scheme?.lowercased() == "https", current.server.host != nil,
              current.server.user == nil, current.server.password == nil, current.server.query == nil,
              current.server.fragment == nil else { throw TransportError.invalidServer }
        var componentsURL = URLComponents(url: current.server.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if let before { componentsURL?.queryItems = [URLQueryItem(name: "before", value: String(before))] }
        guard let url = componentsURL?.url else { throw TransportError.invalidServer }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + current.token, forHTTPHeaderField: "Authorization")
        if let body { request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = body }
        let (data, response) = try await session.data(for: request)
        guard let latest = login(), latest.userId == current.userId, latest.server == current.server,
              latest.token == current.token else { throw TransportError.accountChanged }
        guard let http = response as? HTTPURLResponse else { throw TransportError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw TransportError.server(http.statusCode) }
        return data
    }
}
