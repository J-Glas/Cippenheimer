import Foundation

/// Resolves a web page title and favicon for captured links without blocking capture.
///
/// The resolver keeps a small in-memory cache and de-duplicates concurrent requests for
/// the same URL. All mutable state is confined to the main thread; network callbacks
/// hop back to the main queue before touching the cache or invoking completions.
final class URLMetadataResolver: @unchecked Sendable {
    struct Metadata: Sendable {
        var title: String?
        var favicon: Data?

        static let empty = Metadata(title: nil, favicon: nil)
    }

    private let session: URLSession
    private let maxCacheEntries = 128
    private let maxFaviconBytes = 512 * 1024
    private let maxPageBytes = 4 * 1024 * 1024
    private let requestTimeout: TimeInterval = 8

    private var cache: [String: Metadata] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: Set<String> = []
    private var pendingCompletions: [String: [(Metadata) -> Void]] = [:]
    private var outstandingRequests: [String: Int] = [:]
    private var partialTitles: [String: String] = [:]
    private var partialFavicons: [String: Data] = [:]

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Loads metadata for a link. `completion` is always invoked on the main queue.
    ///
    /// A `nil` title/favicon means the content could not be resolved; this is also cached
    /// so a URL is not fetched repeatedly when the network is unavailable.
    func loadMetadata(for url: URL, completion: @escaping (Metadata) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.loadMetadata(for: url, completion: completion)
            }
            return
        }

        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            completion(.empty)
            return
        }

        let key = url.absoluteString
        if let cached = cache[key] {
            completion(cached)
            return
        }

        if pendingCompletions[key] != nil {
            pendingCompletions[key]?.append(completion)
            return
        }

        inFlight.insert(key)
        pendingCompletions[key] = [completion]
        outstandingRequests[key] = 2

        fetchPageTitle(from: url) { [weak self] title in
            self?.handle(title: title, forKey: key)
        }
        fetchFavicon(forHost: host) { [weak self] favicon in
            self?.handle(favicon: favicon, forKey: key)
        }
    }

    // MARK: - Requests

    private func fetchPageTitle(from url: URL, completion: @escaping (String?) -> Void) {
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Cippenheimer/1.0",
            forHTTPHeaderField: "User-Agent"
        )

        session.dataTask(with: request) { [maxPageBytes] data, response, error in
            var title: String?
            if error == nil,
               let http = response as? HTTPURLResponse,
               (200..<400).contains(http.statusCode),
               let data,
               !data.isEmpty,
               data.count <= maxPageBytes {
                title = Self.extractTitle(from: data)
            }
            DispatchQueue.main.async {
                completion(title)
            }
        }.resume()
    }

    private func fetchFavicon(forHost host: String, completion: @escaping (Data?) -> Void) {
        var components = URLComponents(string: "https://www.google.com/s2/favicons")
        components?.queryItems = [
            URLQueryItem(name: "domain", value: host),
            URLQueryItem(name: "sz", value: "64")
        ]
        guard let faviconURL = components?.url else {
            completion(nil)
            return
        }

        var request = URLRequest(url: faviconURL)
        request.timeoutInterval = requestTimeout
        request.setValue("image/*", forHTTPHeaderField: "Accept")

        session.dataTask(with: request) { [maxFaviconBytes] data, response, error in
            var favicon: Data?
            if error == nil,
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let data,
               !data.isEmpty,
               data.count <= maxFaviconBytes,
               let mimeType = http.value(forHTTPHeaderField: "Content-Type"),
               mimeType.lowercased().hasPrefix("image/") {
                favicon = data
            }
            DispatchQueue.main.async {
                completion(favicon)
            }
        }.resume()
    }

    // MARK: - Result handling

    private func handle(title: String?, forKey key: String) {
        guard outstandingRequests[key] != nil else { return }
        if let title, !title.isEmpty {
            partialTitles[key] = title
            // Publish the title immediately; the favicon may still be loading.
            publish(key: key, metadata: Metadata(title: title, favicon: nil))
        }
        completeRequest(forKey: key)
    }

    private func handle(favicon: Data?, forKey key: String) {
        guard outstandingRequests[key] != nil else { return }
        if let favicon, !favicon.isEmpty {
            partialFavicons[key] = favicon
            // Publish the favicon even when the page title is still loading.
            publish(key: key, metadata: Metadata(title: nil, favicon: favicon))
        }
        completeRequest(forKey: key)
    }

    private func completeRequest(forKey key: String) {
        guard let remaining = outstandingRequests[key] else { return }
        guard remaining <= 1 else {
            outstandingRequests[key] = remaining - 1
            return
        }

        outstandingRequests.removeValue(forKey: key)
        let metadata = Metadata(
            title: partialTitles.removeValue(forKey: key),
            favicon: partialFavicons.removeValue(forKey: key)
        )
        finish(key: key, metadata: metadata)
    }

    private func publish(key: String, metadata: Metadata) {
        let completions = pendingCompletions[key] ?? []
        for completion in completions {
            completion(metadata)
        }
    }

    // MARK: - Cache

    private func finish(key: String, metadata: Metadata) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.finish(key: key, metadata: metadata)
            }
            return
        }

        inFlight.remove(key)
        outstandingRequests.removeValue(forKey: key)
        partialTitles.removeValue(forKey: key)
        partialFavicons.removeValue(forKey: key)
        let completions = pendingCompletions.removeValue(forKey: key) ?? []

        cache[key] = metadata
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        if cacheOrder.count > maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }

        for completion in completions {
            completion(metadata)
        }
    }

    // MARK: - Parsing

    private static func extractTitle(from data: Data) -> String? {
        guard let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let pattern = "<title[^>]*>(.*?)</title>"
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return nil
        }

        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: fullRange),
              match.numberOfRanges > 1,
              let titleRange = Range(match.range(at: 1), in: html) else {
            return nil
        }

        let decoded = decodeHTMLEntities(String(html[titleRange]))
        let collapsed = decoded
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(300))
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var result = value
        let entities: [(String, String)] = [
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&amp;", "&")
        ]
        for (entity, replacement) in entities {
            result = result.replacingOccurrences(
                of: entity,
                with: replacement,
                options: [.caseInsensitive]
            )
        }
        return result
    }
}
