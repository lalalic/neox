import Foundation

/// A local service that Neo's gateway publishes under its dashboard namespace.
///
/// Neo.app knows nothing of the service itself: it signs people in and
/// forwards. The service says which of its files and APIs are reachable by
/// serving a route list on loopback (Agents Relay: `GET /gateway-routes.json`).
/// Neo's own config (`gateway-mounts.json` in the service-config folder) says
/// only which port to read it from, so a service change never needs a
/// Neo.app release.
struct GatewayMount: Equatable {
    /// Neo's gateway namespace; a service's list may claim only these.
    static let uiPrefix = "/dashboard/"
    static let apiPrefix = "/relay/api/"
    static let eventsPath = "/relay/events"

    let port: Int
    let assets: Set<String>
    let uiUpstream: String
    /// Where a Job link from a registered device lands, with `{scope}` for `repo|id`.
    let jobLink: String?
    let apiUpstream: String
    let browser: [String: Set<String>]
    let bearer: [String: Set<String>]
    let bearerRewrite: [String: String]
    let historyOnly: Set<String>
    let csrfAlways: Set<String>
    let streaming: Set<String>
    let eventsUpstream: String?

    private static func valid(_ name: String, maxLength: Int = 64) -> Bool {
        name.count <= maxLength && !name.contains("..") && !name.contains("//") &&
            name.range(of: #"^[a-z0-9][a-z0-9/_-]*$"#, options: .regularExpression) != nil
    }
    private static func validAsset(_ name: String) -> Bool {
        name.isEmpty || (name.count <= 128 && !name.contains("..") && !name.contains("//") && !name.hasPrefix("/") &&
            name.range(of: #"^[A-Za-z0-9._/-]+$"#, options: .regularExpression) != nil)
    }
    private static func validUpstream(_ path: String) -> Bool {
        path.hasPrefix("/") && path.hasSuffix("/") && path.count <= 64 && !path.contains("..") &&
            path.range(of: #"^[A-Za-z0-9/_-]+$"#, options: .regularExpression) != nil
    }
    private static let methods: Set<String> = ["GET", "POST", "PUT", "DELETE"]

    /// Parse a service's route list. Anything outside Neo's namespace, or any
    /// malformed name, rejects the whole list (fail closed).
    static func parse(_ data: Data, port: Int) -> GatewayMount? {
        guard (1...65535).contains(port),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["schemaVersion"] as? Int == 1,
              let ui = root["ui"] as? [String: Any], ui["prefix"] as? String == uiPrefix,
              let uiUpstream = ui["upstream"] as? String, validUpstream(uiUpstream),
              let assetList = ui["assets"] as? [String], assetList.count <= 64, assetList.allSatisfy(validAsset),
              let api = root["api"] as? [String: Any], api["prefix"] as? String == apiPrefix,
              let apiUpstream = api["upstream"] as? String, validUpstream(apiUpstream) else { return nil }
        func table(_ value: Any?) -> [String: Set<String>]? {
            guard let object = (value ?? [String: Any]()) as? [String: Any] else { return nil }
            var result: [String: Set<String>] = [:]
            for (method, names) in object {
                guard methods.contains(method), let names = names as? [String], names.count <= 64,
                      names.allSatisfy({ valid($0) }) else { return nil }
                result[method] = Set(names)
            }
            return result
        }
        func names(_ value: Any?) -> Set<String>? {
            guard let list = (value ?? [String]()) as? [String], list.count <= 64, list.allSatisfy({ valid($0) }) else { return nil }
            return Set(list)
        }
        guard let browser = table(api["browser"]), let bearer = table(api["bearer"]),
              let historyOnly = names(api["historyOnly"]), let csrfAlways = names(api["csrfAlways"]),
              let streaming = names(api["streaming"]),
              let rewrite = (api["bearerRewrite"] ?? [String: String]()) as? [String: String],
              rewrite.allSatisfy({ valid($0.key) && valid($0.value) }) else { return nil }
        var jobLink: String?
        if let link = ui["jobLink"] {
            guard let link = link as? String, link.hasPrefix(uiPrefix), link.count <= 128,
                  link.components(separatedBy: "{scope}").count == 2, link.hasSuffix("{scope}"),
                  !link.contains(".."), !link.contains("?") else { return nil }
            jobLink = link
        }
        var eventsUpstream: String?
        if let events = root["events"] {
            guard let events = events as? [String: Any], events["path"] as? String == eventsPath,
                  let upstream = events["upstream"] as? String, upstream.hasPrefix("/"), upstream.count <= 64,
                  !upstream.contains(".."), upstream.range(of: #"^[A-Za-z0-9/_-]+$"#, options: .regularExpression) != nil
            else { return nil }
            eventsUpstream = upstream
        }
        return GatewayMount(port: port, assets: Set(assetList), uiUpstream: uiUpstream, jobLink: jobLink,
                            apiUpstream: apiUpstream, browser: browser, bearer: bearer, bearerRewrite: rewrite,
                            historyOnly: historyOnly, csrfAlways: csrfAlways, streaming: streaming,
                            eventsUpstream: eventsUpstream)
    }
}

/// The current dashboard mount, refreshed from the service's own route list.
final class GatewayMountRegistry: @unchecked Sendable {
    static let shared = GatewayMountRegistry(
        config: NeoYPaths.serviceConfigDirectory.appendingPathComponent("gateway-mounts.json"))

    private let lock = NSLock()
    private let config: URL?
    private var mount: GatewayMount?
    private var refreshing = false
    private var fetched = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var pinned = false

    init(config: URL?, mount: GatewayMount? = nil) {
        self.config = config
        self.mount = mount
        if mount != nil { fetched = .distantFuture }
    }

    /// The mount to route with now. A stale list is refreshed in the background;
    /// the last good list stays in use while the service restarts.
    var current: GatewayMount? {
        lock.lock(); let value = mount; let stale = !refreshing && Date().timeIntervalSince(fetched) > 30
        if stale { refreshing = true }
        lock.unlock()
        if stale { Task.detached(priority: .utility) { await self.refresh() } }
        return value
    }

    /// Pin a route list without fetching (tests and fixtures only).
    func install(_ mount: GatewayMount?) {
        lock.lock(); self.mount = mount; pinned = true; fetched = .distantFuture; lock.unlock()
    }

    /// Fetch once now, then every 30 seconds.
    func start() {
        lock.lock(); defer { lock.unlock() }
        guard timer == nil, config != nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        source.schedule(deadline: .now(), repeating: 30)
        source.setEventHandler { [weak self] in Task.detached(priority: .utility) { await self?.refresh() } }
        source.resume()
        timer = source
    }

    private struct Config: Decodable { let port: Int; let routes: String }

    func refresh() async {
        defer { lock.withLock { refreshing = false; fetched = Date() } }
        guard let config, !lock.withLock({ pinned }) else { return }
        guard let data = try? Data(contentsOf: config) else {
            // No mount configured: nothing is published.
            lock.withLock { if !pinned { mount = nil } }
            return
        }
        guard let entry = (try? JSONDecoder().decode([String: [Config]].self, from: data))?["mounts"]?.first,
              (1...65535).contains(entry.port), entry.routes.hasPrefix("/"), !entry.routes.contains(".."),
              entry.routes.range(of: #"^[A-Za-z0-9/._-]+$"#, options: .regularExpression) != nil,
              let url = URL(string: "http://127.0.0.1:\(entry.port)\(entry.routes)") else {
            lock.withLock { if !pinned { mount = nil } }
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // A service that is restarting keeps its last good list; a bad list never replaces it.
        guard let (body, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, body.count <= 64 * 1024,
              let parsed = GatewayMount.parse(body, port: entry.port) else { return }
        lock.withLock { if !pinned { mount = parsed } }
    }
}
