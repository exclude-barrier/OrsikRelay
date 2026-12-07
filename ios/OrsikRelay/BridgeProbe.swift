import Foundation

enum ProbeError: Error {
    case invalidAddress
    case unexpectedResponse
}

enum BridgeProbe {
    private struct Health: Decodable {
        let status: String
        let platform: String
        let version: String
    }

    static func check(_ address: String) async throws {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: input),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let baseURL = components.url else {
            throw ProbeError.invalidAddress
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: baseURL.appendingPathComponent("health"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: RejectRedirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ProbeError.unexpectedResponse
        }

        let limit = 16 * 1024
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw ProbeError.unexpectedResponse }
            body.append(byte)
        }
        guard let health = try? JSONDecoder().decode(Health.self, from: body),
              health.status == "ok", health.platform == "hermes-agent",
              !health.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProbeError.unexpectedResponse
        }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
