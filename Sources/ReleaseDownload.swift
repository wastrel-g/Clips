import Foundation

// Only the public release feed and the signed version's archive are downloaded.
final class ReleaseDownload: NSObject, URLSessionTaskDelegate, Sendable {
    static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
            let host = url.host
        else { return false }
        if host == "github.com" { return url.path.hasPrefix("/wastrel-g/Clips/releases/") }
        return host == "release-assets.githubusercontent.com" || host == "objects.githubusercontent.com"
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(Self.allowed) == true ? request : nil)
    }

    static func fetch(_ url: URL, limit: Int) async throws -> Data {
        try await fetch(url, limit: limit, configuration: .ephemeral)
    }

    static func fetch(_ url: URL, limit: Int, configuration config: URLSessionConfiguration) async throws -> Data {
        guard allowed(url) else { throw UpdateError.invalid }
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("Clips", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: ReleaseDownload())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            let final = http.url, allowed(final)
        else { throw UpdateError.connection }
        guard response.expectedContentLength <= limit else { throw UpdateError.invalid }
        var data = Data()
        data.reserveCapacity(min(limit, 4_194_304))
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateError.invalid }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}
