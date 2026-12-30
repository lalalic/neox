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
      "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; connect-src \(NeoPersonalBrowser.origin)\(entry)api/; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; worker-src 'none'",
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
    if p == entry + "api/catalog" || p.hasPrefix(entry + "thumb/") {
      return atlasAsset(p, method, h, auth)
    }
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
  // Pinned external source, cached privately (not under File Server mounts).
  // Never evaluate atlas.js or serve its source code; only the validated
  // data manifest and bounded image blobs are visible to the signed owner.
  static let atlasRevision = "fbaf6a9cb6c64d39ffa0eb869817445d5b25f379"
  static let atlasSource = "https://github.com/lhlGitHub/frame-atlas"
  static var atlasRoot: URL {
    NeoYPaths.supportDirectory.appendingPathComponent("style-workshop-atlas", isDirectory: true)
  }
  private static func privateBytes(_ name: String, max: Int) -> Data? {
    let root = atlasRoot
    let manager = FileManager.default
    guard let directory = try? manager.attributesOfItem(atPath: root.path),
      directory[.type] as? FileAttributeType == .typeDirectory,
      let owner = directory[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid(),
      let mode = directory[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0
    else { return nil }
    let url = root.appendingPathComponent(name)
    guard let a = try? manager.attributesOfItem(atPath: url.path),
      a[.type] as? FileAttributeType == .typeRegular,
      let fileOwner = a[.ownerAccountID] as? NSNumber, fileOwner.uint32Value == getuid(),
      let permissions = a[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
      let size = a[.size] as? NSNumber, (1...max).contains(size.intValue),
      let bytes = try? Data(contentsOf: url), bytes.count == size.intValue
    else { return nil }
    return bytes
  }
  private struct Catalog: Decodable {
    struct Look: Decodable {
      struct Thumbnail: Decodable {
        let name: String
        let sha256: String
      }
      let id: Int
      let sourceID: String
      let name: String
      let group: String
      let recipe: String
      let scenes: [String]
      let images: [Thumbnail]
    }
    let source: String
    let revision: String
    let styles: [Look]
  }
  private static func catalog() -> (Data, Catalog)? {
    guard let raw = privateBytes("catalog.json", max: 160_000),
      let data = try? JSONDecoder().decode(Catalog.self, from: raw),
      data.source == atlasSource, data.revision == atlasRevision, data.styles.count == 32
    else { return nil }
    let expected = Array(101...113) + Array(201...219)
    var n = 0
    for (i, look) in data.styles.enumerated() {
      guard look.id == i + 1, look.sourceID == String(expected[i]),
        !look.name.isEmpty, !look.group.isEmpty, !look.recipe.isEmpty,
        look.recipe.utf8.count <= 2000, (1...2).contains(look.images.count),
        look.scenes.count == look.images.count, look.scenes.allSatisfy({ $0.utf8.count <= 3500 })
      else { return nil }
      for (j, thumb) in look.images.enumerated() {
        guard thumb.name == "\(i+1)-\(j+1).webp", thumb.sha256.count == 64,
          thumb.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
      }
      n += look.images.count
    }
    guard n == 33 else { return nil }
    return (raw, data)
  }
  static func atlasReady() -> Bool { catalog() != nil }
  private static func atlasAsset(
    _ p: String, _ method: String, _ h: [String: String],
    _ auth: (Bool) -> NeoPersonalBrowser.Proof?
  ) -> Reply {
    guard ["GET", "HEAD"].contains(method) else { return Reply(status: 405) }
    let manifest = p == entry + "api/catalog"
    guard h["service-worker"] == nil, h["sec-fetch-site"] == "same-origin",
      manifest
        ? (h["sec-fetch-dest"] == "empty" && h["x-neo-style"] == "art-v1")
        : h["sec-fetch-dest"] == "image"
    else { return Reply(status: 403) }
    guard auth(false) != nil else { return Reply(status: 401) }
    guard let (raw, data) = catalog() else { return Reply(status: 503) }
    if manifest { return Reply(status: 200, body: method == "HEAD" ? nil : raw) }
    let name = String(p.dropFirst((entry + "thumb/").count))
    guard let thumb = data.styles.flatMap({ $0.images }).first(where: { $0.name == name }) else {
      return Reply(status: 404)
    }
    guard let bytes = privateBytes(name, max: 262_144), bytes.count >= 12,
      bytes.prefix(4) == Data("RIFF".utf8), Data(bytes[8..<12]) == Data("WEBP".utf8),
      SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == thumb.sha256,
      let src = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(src) == 1,
      CGImageSourceGetStatus(src) == .statusComplete,
      let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
      let w = properties[kCGImagePropertyPixelWidth as String] as? Int,
      let h = properties[kCGImagePropertyPixelHeight as String] as? Int,
      (1...1536).contains(w), (1...1536).contains(h),
      CGImageSourceCreateImageAtIndex(src, 0, nil) != nil
    else { return Reply(status: 503) }
    return Reply(status: 200, body: method == "HEAD" ? nil : bytes, contentType: "image/webp")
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
    if op == "generate", !atlasReady() { return 503 }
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
