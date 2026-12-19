/// Only an authenticated HTTPS probe establishes Online. Bonjour is proximity only.
enum MasterConnectionStatus {
    static func value(nearby: Bool, authenticated: Bool, checked: Bool, hasCredential: Bool) -> String {
        if authenticated { return "Online" }
        if checked && hasCredential { return "Connection issue" }
        if nearby && !hasCredential { return "Pair needed" }
        if nearby { return "Nearby" }
        return "Remote"
    }
}
