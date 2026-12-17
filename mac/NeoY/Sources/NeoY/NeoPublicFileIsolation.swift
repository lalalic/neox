import Foundation

enum NeoPublicFileIsolation {
    // No allow-same-origin, no Service Worker. Preserve CORS, playback, forms,
    // vetted browser navigation behavior and public preview embedding.
    static let headers = [
        "Content-Security-Policy": "sandbox allow-scripts allow-forms allow-popups allow-downloads allow-top-navigation-by-user-activation; worker-src 'none'",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff"
    ]
    // Only a trusted local HTTP response header reaches here; retain any
    // existing enforcing CSP as an additional policy and never forward cookies.
    static func rewrite(_ responseHeader: Data) -> Data? {
        guard let text=String(data:responseHeader,encoding:.utf8) else{return nil}
        let lines=text.components(separatedBy:"\r\n")
        guard let first=lines.first,first.hasPrefix("HTTP/1."),!first.hasPrefix("HTTP/1.1 1") else{return nil}
        let drop:Set<String>=["set-cookie","set-cookie2","referrer-policy","x-content-type-options","service-worker-allowed"]
        var out=[first]
        for line in lines.dropFirst() {
            guard let colon=line.firstIndex(of:":"),colon != line.startIndex else {return nil}
            let name=line[..<colon].lowercased()
            guard !name.contains(where: { $0.isWhitespace }) else{return nil}
            if !drop.contains(name){out.append(line)}
        }
        out += headers.sorted{$0.key<$1.key}.map{"\($0.key): \($0.value)"}
        return Data((out.joined(separator:"\r\n")+"\r\n\r\n").utf8)
    }
}
