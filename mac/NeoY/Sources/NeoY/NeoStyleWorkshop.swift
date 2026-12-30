import CryptoKit
import Foundation
import ImageIO

/// Owner browser boundary only. The Rust product service owns the job and its files.
enum NeoStyleWorkshop {
  static let entry = "/style-workshop/"
  static let alias = "/style-workshop"
  static var pageURL: URL { URL(string: NeoPersonalBrowser.origin + entry)! }
  static let limit = 1_410_000
  struct Reply {
    let status: Int
    var body: Data? = nil
    var contentType = "application/json; charset=utf-8"
    var headers = security
  }
  static let security = [
    "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY", "Cross-Origin-Resource-Policy": "same-origin",
    "Cross-Origin-Opener-Policy": "same-origin",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
    "Content-Security-Policy":
      "default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: data:; connect-src \(NeoPersonalBrowser.origin)\(entry)api/; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; worker-src 'none'",
  ]
  static func owns(_ p: String) -> Bool { p == alias || p.hasPrefix(entry) }
  static func action(_ p: String) -> String? {
    ["generate", "status", "result"].first { entry + "api/" + $0 == p }
  }
  static func maxBytes(_ p: String) -> Int? { action(p).map { $0 == "generate" ? limit : 512 } }
  static func page(
    _ p: String, _ method: String, _ h: [String: String],
    _ auth: (Bool) -> NeoPersonalBrowser.Proof?
  ) -> Reply {
    let urls: [String: (String, String, String, String)] = [
      entry: ("StyleWorkshop", "html", "text/html", "document"),
      entry + "style.css": ("StyleWorkshop", "css", "text/css", "style"),
      entry + "app.mjs": ("StyleWorkshopApp", "mjs", "text/javascript", "script"),
      entry + "looks.mjs": ("StyleWorkshopLooks", "mjs", "text/javascript", "script"),
    ]
    guard let asset = urls[p == alias ? entry : p] else { return Reply(status: 404) }
    guard ["GET", "HEAD"].contains(method) else { return Reply(status: 405) }
    let doc = asset.3 == "document"
    guard h["service-worker"] == nil,
      doc
        ? NeoPersonalBrowser.navigation(h)
        : (h["sec-fetch-site"] == "same-origin" && h["sec-fetch-dest"] == asset.3)
    else { return Reply(status: 403) }
    guard let proof = auth(doc && method == "GET") else {
      if doc && method == "GET" {
        var r = Reply(status: 303)
        r.headers["Location"] = NeoPersonalBrowser.loginLocation(entry)
        return r
      }
      return Reply(status: 401)
    }
    if p == alias {
      var r = Reply(status: 302)
      r.headers["Location"] = entry
      return r
    }
    guard let url = Bundle.main.url(forResource: asset.0, withExtension: asset.1),
      let bytes = try? Data(contentsOf: url), bytes.count <= 150_000
    else { return Reply(status: 503) }
    var r = Reply(
      status: 200, body: method == "HEAD" ? nil : bytes, contentType: asset.2 + "; charset=utf-8")
    if doc { r.headers["Set-Cookie"] = proof.cookie }
    if method == "HEAD" {
      r.headers["Content-Length"] = String(bytes.count)
      r.headers["Content-Type"] = r.contentType
    }
    return r
  }
  static func reject(
    _ op: String, _ method: String, _ h: [String: String], _ body: Data?, _ signed: () -> Bool
  ) -> Int? {
    guard method == "POST" else { return 405 }
    guard h["origin"] == NeoPersonalBrowser.origin, h["sec-fetch-site"] == "same-origin",
      h["sec-fetch-mode"] == "cors", h["sec-fetch-dest"] == "empty", h["x-neo-style"] == "art-v1",
      h["service-worker"] == nil
    else { return 403 }
    guard signed() else { return 401 }
    guard h["content-type"] == "application/json" else { return 415 }
    guard let b = body, !b.isEmpty else { return 400 }
    return b.count <= (op == "generate" ? limit : 512) ? nil : 413
  }
  /// Read only complete, decodable PNG; reject trailing/polyglot files and images
  /// above the bound before requesting pixel decode. Browser never gets other bytes.
  static func validPNG(_ bytes: Data, max: Int, dimension: Int) -> Bool {
    guard (45...max).contains(bytes.count),
      bytes.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]),
      bytes.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
      let src = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(src) == 1,
      CGImageSourceGetStatus(src) == .statusComplete,
      let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
      let w = p[kCGImagePropertyPixelWidth as String] as? Int,
      let h = p[kCGImagePropertyPixelHeight as String] as? Int,
      (1...dimension).contains(w), (1...dimension).contains(h),
      let image = CGImageSourceCreateImageAtIndex(
        src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      image.width == w, image.height == h
    else { return false }
    return true
  }
  static func command(_ op: String, _ body: Data) -> Data? {
    guard action(entry + "api/" + op) != nil,
      var v = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
      let k = v["key"] as? String, let uuid = UUID(uuidString: k), uuid.uuidString.lowercased() == k
    else { return nil }
    if op == "generate" {
      guard Set(v.keys) == ["key", "style", "prompt", "png"], let n = v["style"] as? NSNumber,
        CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == Double(n.intValue),
        (1...32).contains(n.intValue),
        let p = v["prompt"] as? String, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        p.utf8.count <= 6000
      else { return nil }
      if !(v["png"] is NSNull) {
        guard let s = v["png"] as? String, s.utf8.count <= 1_398_104,
          let bytes = Data(base64Encoded: s), validPNG(bytes, max: 1_048_576, dimension: 1024)
        else { return nil }
      }
    } else if Set(v.keys) != ["key"] {
      return nil
    }
    v["action"] = op
    return try? JSONSerialization.data(withJSONObject: v)
  }
  static func forward(_ op: String, _ command: Data, _ bridge: String, _ port: UInt16) async
    -> Reply
  {
    let url = URL(string: "http://127.0.0.1:\(port)/dots/_machine/style-workshop")!
    var req = URLRequest(url: url, timeoutInterval: 12)
    req.httpMethod = "POST"
    req.setValue(NeoPersonalBrowser.host, forHTTPHeaderField: "Host")
    req.setValue(bridge, forHTTPHeaderField: "X-Neo-Personal-Gateway")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = command
    do {
      let (b, raw) = try await NeoPersonalUpstream.session.data(for: req)
      guard let http = raw as? HTTPURLResponse else { return Reply(status: 502) }
      guard [200, 202].contains(http.statusCode) else {
        return Reply(
          status: [401, 403, 404, 409, 413, 422, 429, 503].contains(http.statusCode)
            ? http.statusCode : 502)
      }
      guard http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true,
        b.count <= (op == "result" ? 7_000_000 : 512),
        let v = try JSONSerialization.jsonObject(with: b) as? [String: Any],
        let sent = try JSONSerialization.jsonObject(with: command) as? [String: Any],
        let key = sent["key"] as? String, v["key"] as? String == key,
        let phase = v["status"] as? String,
        ["submitted", "working", "completed", "failed"].contains(phase),
        Set(v.keys).isSubset(
          of: op == "result"
            ? ["key", "status", "sha256", "png", "code"] : ["key", "status", "sha256", "code"]),
        v["code"] == nil || v["code"] as? String == "invalid_image"
      else { return Reply(status: 502) }
      if phase == "completed" {
        guard let sha = v["sha256"] as? String, sha.utf8.count == 64,
          sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return Reply(status: 502) }
        if op == "result" {
          guard let s = v["png"] as? String, let bytes = Data(base64Encoded: s),
            validPNG(bytes, max: 5_242_880, dimension: 2048),
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == sha
          else { return Reply(status: 422) }
        }
      } else if v["png"] != nil || v["sha256"] != nil {
        return Reply(status: 502)
      }
      return Reply(status: http.statusCode, body: b)
    } catch { return Reply(status: 503) }
  }
}
