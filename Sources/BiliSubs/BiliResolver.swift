import Foundation

enum BiliError: LocalizedError {
    case badURL
    case api(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "Enter a BV link/ID, or a direct .mp4 / .m3u8 URL."
        case .api(let message): return "Bilibili: \(message)"
        }
    }
}

/// Turns a Bilibili page link into a playable MP4 using Bilibili's web endpoints.
/// These endpoints are not an official public API and can change or refuse requests.
/// No login is used, so only freely viewable videos work, at limited quality.
enum BiliResolver {
    static let userAgent = "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func resolve(_ input: String) async throws -> VideoSource {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var page = trimmed

        // Follow b23.tv short links to the full video URL.
        if let url = URL(string: trimmed), url.host?.lowercased() == "b23.tv" {
            let (_, response) = try await URLSession.shared.data(for: request(url))
            page = response.url?.absoluteString ?? trimmed
        }

        let host = URL(string: page)?.host?.lowercased() ?? ""
        let isBiliPage = host == "bilibili.com" || host.hasSuffix(".bilibili.com")
        let isBareID = page.range(of: "^BV[0-9A-Za-z]{10}$", options: .regularExpression) != nil

        guard isBiliPage || isBareID else {
            guard let url = URL(string: page),
                  ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else {
                throw BiliError.badURL
            }
            return VideoSource(url: url, title: url.lastPathComponent)
        }

        guard let range = page.range(of: "BV[0-9A-Za-z]{10}", options: .regularExpression) else {
            throw BiliError.badURL
        }
        let bvid = String(page[range])
        let part = URLComponents(string: page)?.queryItems?
            .first { $0.name == "p" }?.value.flatMap(Int.init) ?? 1

        let info: ViewData = try await get("x/web-interface/view", ["bvid": bvid])
        let selected = info.pages.first { $0.page == part }
        let cid = selected?.cid ?? info.cid

        let play: PlayData = try await get("x/player/playurl", [
            "bvid": bvid, "cid": String(cid), "platform": "html5", "high_quality": "1"
        ])
        guard play.durl.count == 1, var components = URLComponents(string: play.durl[0].url) else {
            throw BiliError.api("no single-file MP4 is available for this video.")
        }
        components.scheme = "https"
        guard let url = components.url else { throw BiliError.badURL }
        return VideoSource(url: url, title: info.title)
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        return request
    }

    private static func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var components = URLComponents(string: "https://api.bilibili.com/\(path)")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await URLSession.shared.data(for: request(components.url!))

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw BiliError.api("request failed (HTTP \(status)).") }

        let head = try JSONDecoder().decode(Status.self, from: data)
        guard head.code == 0 else { throw BiliError.api("\(head.message) (code \(head.code)).") }
        return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    }

    private struct Status: Decodable { let code: Int; let message: String }
    private struct Envelope<T: Decodable>: Decodable { let data: T }
    private struct ViewData: Decodable {
        struct Page: Decodable { let cid: Int; let page: Int }
        let title: String
        let cid: Int
        let pages: [Page]
    }
    private struct PlayData: Decodable {
        struct Segment: Decodable { let url: String }
        let durl: [Segment]
    }
}
