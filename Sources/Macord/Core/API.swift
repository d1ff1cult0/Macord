import Foundation
import OSLog

/// What went wrong with the connection. Never names, messages or tokens.
let log = Logger(subsystem: "io.github.d1ff1cult0.macord", category: "connection")

/// Where Macord connects. Overridable so the app can run against the local mock server.
enum Endpoint {
    static let mock = ProcessInfo.processInfo.environment["MACORD_MOCK"]
    static let api = mock.map { "http://\($0)/api/v9" } ?? "https://discord.com/api/v9"
    static let gateway = mock.map { "ws://\($0)/gateway" } ?? "wss://gateway.discord.gg"
    static let cdn = mock.map { "http://\($0)/cdn" } ?? "https://cdn.discordapp.com"
    static let media = mock.map { "http://\($0)/cdn" } ?? "https://media.discordapp.net"
    static let remoteAuth = "wss://remote-auth-gateway.discord.gg/?v=2"
}

enum Client {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let userAgent = "Macord/\(version) (macOS; arm64)"

    /// Macord says what it is. It does not pretend to be the official client.
    static let properties: [String: Any] = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return ["os": "Mac OS X", "os_version": "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", "os_arch": "arm64",
                "browser": "Macord", "device": "", "client_version": version, "system_locale": locale]
    }()
    static let locale = Locale.preferredLanguages.first ?? "en-US"
    static let encodedProperties = (try? JSONSerialization.data(withJSONObject: properties))?.base64EncodedString() ?? ""
}

struct Response {
    var status: Int
    var json: JSON
    var ok: Bool { (200..<300).contains(status) }

    /// Something worth showing to the user.
    var problem: String {
        if status == 0 { return "Couldn't reach Discord. Check your connection." }
        if json["captcha_key"].isArray { return "Discord is asking for a captcha here, which Macord can't show. Do this once in the official app or on discord.com." }
        if json["code"].int == 60003 { return "This needs your two-factor code. Do it in the official app or on discord.com." }
        var details: [String] = []
        func walk(_ j: JSON) {
            if j["_errors"].isArray { details += j["_errors"].compactMap { $0["message"].string }; return }
            j.forEachMember { walk($1) }
        }
        walk(json["errors"])
        if !details.isEmpty { return details.joined(separator: "\n") }
        return json["message"].string ?? "Discord returned an error (\(status))."
    }
}

final class API: NSObject {
    static let shared = API()
    var token: String?
    /// Called when Discord says the token is no longer good.
    var onUnauthorized: ((String) -> Void)?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": Client.userAgent]
        return URLSession(configuration: c, delegate: nil, delegateQueue: nil)
    }()

    typealias Handler = (Response) -> Void

    func get(_ path: String, _ query: [String: String] = [:], _ then: @escaping Handler) { send("GET", path, query: query, then) }
    func post(_ path: String, _ body: Any? = nil, _ then: @escaping Handler = { _ in }) { send("POST", path, body: body ?? [String: Any](), then) }
    func patch(_ path: String, _ body: Any, _ then: @escaping Handler = { _ in }) { send("PATCH", path, body: body, then) }
    func put(_ path: String, _ body: Any? = nil, _ then: @escaping Handler = { _ in }) { send("PUT", path, body: body ?? [String: Any](), then) }
    func delete(_ path: String, _ then: @escaping Handler = { _ in }) { send("DELETE", path, then) }

    /// Sends a request; `then` always runs on the main thread.
    func send(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, attempt: Int = 0, _ then: @escaping Handler) {
        var c = URLComponents(string: Endpoint.api + path)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        if let token { r.setValue(token, forHTTPHeaderField: "Authorization") }
        r.setValue(Client.encodedProperties, forHTTPHeaderField: "X-Super-Properties")
        r.setValue(Client.locale, forHTTPHeaderField: "X-Discord-Locale")
        r.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Discord-Timezone")
        if let body {
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        session.dataTask(with: r) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.map(JSON.parse) ?? .null
            DispatchQueue.main.async {
                guard let self else { return }
                if status == 429, attempt < 4 {
                    let wait = min(30, json["retry_after"].double ?? 1)
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.1) { self.send(method, path, query: query, body: body, attempt: attempt + 1, then) }
                    return
                }
                if status >= 500, method == "GET", attempt < 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.send(method, path, query: query, body: body, attempt: attempt + 1, then) }
                    return
                }
                if status == 401 { self.doubt("\(method) \(API.anonymous(path))", json["code"].int) }
                then(Response(status: status, json: json))
            }
        }.resume()
    }

    private var doubting = false
    /// Discord also answers 401 when it wants two-factor, or doesn't let this kind of login do something.
    /// Only when it doesn't even recognise who we are has the login really ended.
    func doubt(_ what: String, _ code: Int?) {
        log.notice("401 from \(what, privacy: .public), code \(code ?? 0)")
        guard let token, !doubting else { return }
        doubting = true
        var r = URLRequest(url: URL(string: Endpoint.api + "/users/@me")!)
        r.setValue(token, forHTTPHeaderField: "Authorization")
        session.dataTask(with: r) { [weak self] _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            log.notice("checking the login: status \(status)")
            DispatchQueue.main.async {
                guard let self else { return }
                self.doubting = false
                if status == 401, self.token == token { self.onUnauthorized?("Discord no longer accepts this login (\(what)).") }
            }
        }.resume()
    }

    /// A path without the ids in it, for the log.
    static func anonymous(_ path: String) -> String { path.split(separator: "/").map { $0.contains { $0.isNumber } && $0.count > 8 ? "…" : String($0) }.joined(separator: "/") }

    /// Streams a file straight from disk to Discord's storage, so big uploads never sit in memory.
    func upload(_ file: URL, to destination: String, progress: @escaping (Double) -> Void, _ then: @escaping (Bool) -> Void) -> URLSessionTask {
        var r = URLRequest(url: URL(string: destination)!)
        r.httpMethod = "PUT"
        r.timeoutInterval = 3600
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        var observation: NSKeyValueObservation?
        let task = session.uploadTask(with: r, fromFile: file) { _, response, _ in
            observation?.invalidate()
            let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
            DispatchQueue.main.async { then(ok) }
        }
        observation = task.progress.observe(\.fractionCompleted) { p, _ in
            let f = p.fractionCompleted
            DispatchQueue.main.async { progress(f) }
        }
        task.resume()
        return task
    }

    static func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
}
