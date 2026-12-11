import AppKit
import Foundation

/// Optional browser semantic enhancer. Never acquires a Session, switches
/// Tabs, takes screenshots, or calls snapshot() (which would invalidate
/// WebHelm's live generation-bound element refs). Only read-only page_info()
/// and js() are used on an already CLI-owned, verified foreground Tab.
@available(macOS 14.0, *)
enum NeoSpriteWebHelmSnapshot {
    /// The session's document must be focused AND match the foreground
    /// AXWebArea URL *before* DOM inspection, and still match afterwards.
    /// This rules out background tabs/windows and stale navigation.
    private static let scriptTemplate = #"""
    return await (async()=>{
      const expected=__EXPECTED_URL__;
      const first=await page_info();
      if(first.url!==expected) return {verified:false};
      const focused=await js("document.hasFocus() && document.visibilityState === 'visible'");
      if(focused!==true) return {verified:false};
      const labels=await js(`(()=>Array.from(document.querySelectorAll('button,[role="button"],a[href],img,[role="img"],summary')).filter(e=>{const r=e.getBoundingClientRect(),s=getComputedStyle(e);return r.width>0&&r.height>0&&s.visibility==='visible'&&s.display!=='none'}).slice(0,35).map(e=>{const r=e.getBoundingClientRect();return {role:e.tagName==='IMG'||e.getAttribute('role')==='img'?'image':e.tagName==='A'?'link':'button',name:String(e.getAttribute('aria-label')||e.getAttribute('alt')||e.getAttribute('title')||e.innerText||'').trim().slice(0,42),rect:[window.screenX+(window.outerWidth-window.innerWidth)/2+r.x,window.screenY+window.outerHeight-window.innerHeight+r.y,r.width,r.height]}}))()`);
      const last=await page_info();
      const stillFocused=await js("document.hasFocus() && document.visibilityState === 'visible'");
      if(last.url!==expected || stillFocused!==true) return {verified:false};
      return {verified:true,url:last.url,labels};
    })()
    """#

    static func script(for expectedURL: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [expectedURL]),
              let wrapped = String(data: data, encoding: .utf8), wrapped.count >= 2 else { return nil }
        let literal = String(wrapped.dropFirst().dropLast())
        return scriptTemplate.replacingOccurrences(of: "__EXPECTED_URL__", with: literal)
    }

    static func eligibleSession(status: [String: Any], listing: [String: Any],
                                frontmostPID: Int32) -> String? {
        guard let chrome = status["managed_chrome"] as? [String: Any],
              (chrome["pid"] as? NSNumber)?.int32Value == frontmostPID,
              let count = listing["session_count"] as? Int, count == 1,
              let sessions = listing["sessions"] as? [[String: Any]],
              sessions.count == 1,
              let id = sessions[0]["session_id"] as? String,
              id.count == 16,
              id.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }) else {
            return nil
        }
        return id
    }

    /// Validate exact page identity locally, then return only allowlisted
    /// semantic labels. No page URL, title, value, pixels or refs go to Jev.
    static func labels(response: [String: Any], expectedURL: String,
                       primaryTop: CGFloat = 0) -> [NeoSpriteTargetResolver.WebHelmLabel] {
        guard response["ok"] as? Bool == true,
              let value = response["value"] as? [String: Any],
              value["verified"] as? Bool == true,
              let url = value["url"] as? String, url == expectedURL,
              let rows = value["labels"] as? [[String: Any]], rows.count <= 35 else { return [] }
        return rows.compactMap { row in
            guard let role = row["role"] as? String,
                  ["button", "link", "image"].contains(role),
                  let name = row["name"] as? String,
                  let semantic = NeoSpriteTargetResolver.description(role: "AXButton", title: name, help: nil) else {
                return nil
            }
            let rect: CGRect? = {
                guard let numbers = row["rect"] as? [NSNumber], numbers.count == 4,
                      numbers.allSatisfy({ $0.doubleValue.isFinite }),
                      numbers[2].doubleValue > 0, numbers[3].doubleValue > 0 else { return nil }
                return CGRect(x: numbers[0].doubleValue,
                              y: Double(primaryTop) - numbers[1].doubleValue - numbers[3].doubleValue,
                              width: numbers[2].doubleValue, height: numbers[3].doubleValue)
            }()
            return .init(role: role, description: semantic, bounds: rect)
        }
    }

    /// Only the existing default WebHelm daemon and its single CLI-owned
    /// Session are eligible. Never starts WebHelm merely to animate Sprite.
    static func readVerifiedLabels(frontmostPID: Int32, activeURL: String,
                                   primaryTop: CGFloat) -> [NeoSpriteTargetResolver.WebHelmLabel] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let socket = home.appendingPathComponent(".config/webhelm/runtime/session-node.sock")
        let executable = home.appendingPathComponent(".local/bin/webhelm")
        guard FileManager.default.fileExists(atPath: socket.path),
              FileManager.default.isExecutableFile(atPath: executable.path),
              activeURL.hasPrefix("https://") || activeURL.hasPrefix("http://") else { return [] }
        guard let status = run(executable, arguments: ["status"]),
              let listing = run(executable, arguments: ["session", "list"]),
              let id = eligibleSession(status: status, listing: listing,
                                       frontmostPID: frontmostPID),
              let checkedScript = script(for: activeURL),
              let response = run(executable, arguments: ["session", "exec", id], input: checkedScript) else {
            return []
        }
        return labels(response: response, expectedURL: activeURL, primaryTop: primaryTop)
    }

    /// A short, bounded subprocess instead of permanent agents, new sockets,
    /// an untrusted shell, or a blocking call on the animation thread.
    private static func run(_ executable: URL, arguments: [String], input: String? = nil) -> [String: Any]? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        if let input, let stdin {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let deadline = Date().addingTimeInterval(2.5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if process.isRunning { process.terminate(); process.waitUntilExit(); return nil }
        guard process.terminationStatus == 0 else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard data.count <= 30_000 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
