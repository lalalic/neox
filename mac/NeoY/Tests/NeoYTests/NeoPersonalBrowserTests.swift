import Foundation
import CryptoKit
import XCTest
@testable import NeoY

final class NeoPersonalBrowserTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var t = 10_000_000.0 }
    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let otp = root.appendingPathComponent("otp")
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: attrs)
        try FileManager.default.createDirectory(at: otp, withIntermediateDirectories: false, attributes: attrs)
        return (root, otp)
    }
    private func store(_ text:String, at file: URL) throws {
        try Data(text.utf8).write(to:file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath:file.path)
    }
    private func mint(_ code:String, now:TimeInterval, at root:URL) throws {
        let key=Data(repeating:0x44,count:32), id="isolated-fixture"
        let mac=HMAC<SHA256>.authenticationCode(for:Data((id+":"+code).utf8),using:SymmetricKey(data:key))
        try store(key.map{String(format:"%02x",$0)}.joined(),at:root.appendingPathComponent("dots-code-key"))
        let record: [String:Any] = ["id":id,"expiresAt":Int64(now*1000+119_000),"failures":0,
                                   "mac":mac.map{String(format:"%02x",$0)}.joined()]
        try store(String(decoding:JSONSerialization.data(withJSONObject:record),as:UTF8.self),at:root.appendingPathComponent("dots-once.json"))
    }
    func testDotsMobileRoutingAcceptsExactSeatAndAnswerOnly() throws {
        let seat = String(repeating: "a", count: 48), q = String(repeating: "b", count: 48)
        let select: [String:Any] = ["seatId": seat, "slot": 2, "generation": 7]
        var answer = select
        answer["questionId"] = q
        answer["requestId"] = "fixture-request"
        answer["text"] = "hello"
        func data(_ object:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        XCTAssertEqual(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-agents",body:nil)?.route, "mobile-agents")
        XCTAssertNotNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-thread",body:try data(select)))
        // Other Neos hosts use slot bands (muse.1 = 1001); out-of-range numbers stay rejected.
        var muse = select; muse["slot"] = 1001
        XCTAssertNotNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-thread",body:try data(muse)))
        for bad in [0, -1, 100_000] {
            var outOfRange = select; outOfRange["slot"] = bad
            XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-thread",body:try data(outOfRange)))
        }
        let call = try XCTUnwrap(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer)))
        XCTAssertEqual(call.route,"answer")
        let mapped = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(call.body)) as? [String:Any])
        XCTAssertEqual(mapped["answer"] as? String,"hello")
        XCTAssertEqual(mapped["questionId"] as? String,q)
        answer["questionId"] = NSNull()
        XCTAssertEqual(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer))?.route,"steer")
        answer["attachments"] = [["name":"synthetic.txt","data":"SGVsbG8="]]
        answer["text"] = ""
        let upload = try XCTUnwrap(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer)))
        let forwarded = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(upload.body)) as? [String:Any])
        XCTAssertEqual(forwarded["attachments"] as? [[String:String]], [["name":"synthetic.txt","data":"SGVsbG8="]])
        answer["attachments"] = [["name":"synthetic.txt","path":"/tmp/unsafe"]]
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer)))
        answer["attachments"] = [[String:String]]()
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer)))
        answer["operation"]="delete-archive"
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-send",body:try data(answer)))
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/close",body:try data(select)))
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-clear",body:try data(select)))
        var clear=select;clear["confirmed"]=false
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-clear",body:try data(clear)))
        clear["confirmed"]=1
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-clear",body:try data(clear)))
        clear["confirmed"]=true
        XCTAssertEqual(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-clear",body:try data(clear))?.route,"close")
        clear["generation"]=0
        XCTAssertNil(NeoMobileDotsGateway.call(path:"/mobile/actions/dots-clear",body:try data(clear)))

    }

    func testNativeMenuIssuerSharesExistingCodeContract() throws {
        let (root, otp) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let clock = Clock()
        let auth = NeoPersonalBrowser(root: root, otp: otp, now: { clock.t })
        XCTAssertNil(auth.mintLocalCode())
        try store(#"{"enabled":true,"publicFiles":[],"privateMounts":[]}"#, at: root.appendingPathComponent("policy.json"))
        let path = otp.appendingPathComponent("dots-once.json")
        let first = try XCTUnwrap(auth.mintLocalCode())
        XCTAssertTrue(first.digits.count == 6 && first.digits.allSatisfy(\.isASCII))
        XCTAssertEqual(first.expiresAt.timeIntervalSince1970, clock.t + 120, accuracy: 0.001)
        let bytes = try Data(contentsOf: path)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(record.keys), ["id", "expiresAt", "failures", "mac"])
        XCTAssertEqual((record["id"] as? String)?.count, 32)
        XCTAssertEqual((record["mac"] as? String)?.count, 64)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(auth.login(code: first.digits) != nil)
        XCTAssertNil(auth.login(code: first.digits))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))

        let expired = try XCTUnwrap(auth.mintLocalCode())
        clock.t += 120
        XCTAssertNil(auth.login(code: expired.digits))
        let lock = otp.appendingPathComponent(".code-lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        XCTAssertNil(auth.mintLocalCode())
        try FileManager.default.removeItem(at: lock)
        let key = otp.appendingPathComponent("dots-code-key")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key.path)
        XCTAssertNil(auth.mintLocalCode())
    }

    func testOneCodeAcrossAppsRollingActivityAndRestartRevocation() throws {
        let (root, otp) = try fixture(); defer { try? FileManager.default.removeItem(at:root) }
        let clock=Clock(),auth=NeoPersonalBrowser(root:root,otp:otp,now:{clock.t})
        try mint("012345",now:clock.t,at:otp)
        XCTAssertNil(auth.login(code:"942012"))
        let set=try XCTUnwrap(auth.login(code:"012345"))
        XCTAssertTrue(set.contains("Secure; HttpOnly; SameSite=Lax"))
        let cookie=try XCTUnwrap(set.split(separator:";").first).description
        XCTAssertNil(auth.login(code:"012345"))
        let first=try XCTUnwrap(auth.proof(cookie:cookie, refresh:true))
        XCTAssertNotEqual(first.capability,first.dashboardCSRF)
        XCTAssertFalse(auth.validate(cap:first.dashboardCSRF))
        XCTAssertFalse(auth.validate(cap:first.capability,scope:"dashboard-v1"))
        let restarted=NeoPersonalBrowser(root:root,otp:otp,now:{clock.t})
        XCTAssertEqual(restarted.proof(cookie:cookie,refresh:false)?.capability, first.capability)
        XCTAssertEqual(restarted.proof(cookie:cookie,refresh:false)?.dashboardCSRF, first.dashboardCSRF)
        clock.t += 29 * 86400
        XCTAssertTrue(restarted.validate(cap:first.capability,active:true))
        clock.t += 29 * 86400
        XCTAssertTrue(restarted.validate(cap:first.capability)) // passive read cannot renew
        clock.t += 2 * 86400
        XCTAssertFalse(restarted.validate(cap:first.capability))
        XCTAssertNil(restarted.proof(cookie:cookie,refresh:false))
        try mint("442211",now:clock.t,at:otp)
        let next=try XCTUnwrap(restarted.login(code:"442211").flatMap{$0.split(separator:";").first?.description})
        let proof=try XCTUnwrap(restarted.proof(cookie:next,refresh:false))
        XCTAssertTrue(restarted.validate(cap:proof.dashboardCSRF,revoke:true,scope:"dashboard-v1"))
        XCTAssertNil(restarted.proof(cookie:next,refresh:false))
        XCTAssertFalse(restarted.validate(cap:proof.capability))
    }
    func testBrowserIntentFileBoundariesAndRedirects() {
        let p=NeoPersonalBrowser.Policy(enabled:true,publicFiles:["neo-mcp.py","capture-pages/signup.html"],privateMounts:["private"])
        XCTAssertTrue(NeoPersonalBrowser.navigation(["sec-fetch-mode":"navigate","sec-fetch-dest":"document"]))
        XCTAssertFalse(NeoPersonalBrowser.navigation(["sec-fetch-mode":"cors","sec-fetch-dest":"empty"]))
        XCTAssertFalse(NeoPersonalBrowser.navigation(["sec-fetch-mode":"navigate","sec-fetch-dest":"iframe"]))
        XCTAssertEqual(NeoPersonalBrowser.fileAccess(path:"/files/neo-mcp.py",policy:p,topLevel:false,signedIn:false),.shared)
        XCTAssertEqual(NeoPersonalBrowser.fileAccess(path:"/files/private/",policy:p,topLevel:true,signedIn:true),.ownerDownload)
        for name in ["/files/private/file", "/public/private/file"] {
            XCTAssertEqual(NeoPersonalBrowser.fileAccess(path:name,policy:p,topLevel:false,signedIn:true),.denied)
            XCTAssertEqual(NeoPersonalBrowser.fileAccess(path:name,policy:p,topLevel:true,signedIn:false),.denied)
        }
        for name in ["/files/private/%2e%2e/secret", "/files/private/.env", "/files/private/%252e", "/public/neo-mcp.py", "/files/unknown/index.html"] {
            XCTAssertEqual(NeoPersonalBrowser.fileAccess(path:name,policy:p,topLevel:true,signedIn:true),.denied)
        }
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("https://host.example",policy:p),"/dots")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("//host.example",policy:p),"/dots")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/sprite-studio",policy:p),"/sprite-studio/")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/sprite-studio/",policy:p),"/sprite-studio/")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/sprite-studio/studio.mjs",policy:p),"/dots")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/sprite-studio/?x=1",policy:p),"/dots")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/files/private/a%20b",policy:p),"/files/private/a%20b")
        XCTAssertEqual(NeoPersonalBrowser.loginTarget("/dashboard/#/jel/example%7Ctest",policy:p),"/dashboard/#/jel/example%7Ctest")
    }
    @MainActor
    func testNativeHTTPGateAndMachineAuthRemainSeparate() async throws {
        let (root,otp) = try fixture(); defer { try? FileManager.default.removeItem(at:root) }
        let clock=Clock(),auth=NeoPersonalBrowser(root:root,otp:otp,now:{clock.t})
        try mint("012345",now:clock.t,at:otp)
        try store(#"{"enabled":true,"publicFiles":["fixture.txt"],"privateMounts":["private"]}"#, at:root.appendingPathComponent("policy.json"))
        try store(String(repeating:"d",count:64),at:root.appendingPathComponent("dots-upstream.key"))
        try store("public fixture",at:root.appendingPathComponent("fixture.txt"))
        try store("not public",at:root.appendingPathComponent("unlisted.txt"))
        let port=UInt16.random(in:30000...49000)
        let server=MCPServer(name:"Personal fixture",version:"1",port:port,personalBrowser:auth,personalAdapterPort:port+1,fixtureLoopback:true)
        let deviceID = UUID().uuidString
        let mobileClient = "neo-dcr-fixture-owner-phone"
        let mobileBearer = "synthetic-approval-access"
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let wallTime = Date().timeIntervalSince1970
        let oauthFile = root.appendingPathComponent("oauth.json")
        let records: [String: Any] = [
            "version": 1, "clientID": "fixture", "tokenEpoch": digest(digest("test-mcp-only")),
            "clients": [["id": mobileClient, "clientName": "Neo Mobile registered device: \(deviceID)",
                         "createdAt": wallTime]],
            "access": [["digest": digest(mobileBearer), "clientID": mobileClient, "expiresAt": wallTime + 600,
                        "grantID": "fixture-family", "ownerMobileDeviceID": deviceID]],
            "refresh": [["digest": digest("synthetic-refresh"), "clientID": mobileClient, "expiresAt": wallTime + 900,
                         "grantID": "fixture-family", "ownerMobileDeviceID": deviceID]]
        ]
        try JSONSerialization.data(withJSONObject: records).write(to: oauthFile)
        try prepareOAuthFixtureConfig(root)
        server.configureOAuth(clientID:"fixture",consentToken:"test-mcp-only",stateURL:oauthFile)
        server.setPrivilegedAccessToken("test-mcp-only")
        server.setStaticFileRoot(root)
        try server.start(); defer {server.stop()}
        for _ in 0..<100 where !server.isRunning { try await Task.sleep(nanoseconds:20_000_000) }
        XCTAssertTrue(server.isRunning)
        let nav=["Sec-Fetch-Mode: navigate","Sec-Fetch-Dest: document"]
        func request(_ url:String,_ headers:[String]=[],body:String?=nil) throws -> String {
            let p=Process(),output=Pipe()
            p.executableURL=URL(fileURLWithPath:"/usr/bin/curl")
            p.arguments=["-sS","--noproxy","*","--max-time","5","-i","-H","Host: my.neo.qili2.com","-H","CF-Ray: fixture"] +
                headers.flatMap{["-H",$0]} + (body.map{["--data",$0]} ?? []) + ["http://127.0.0.1:\(port)"+url]
            p.standardOutput=output; p.standardError=Pipe(); try p.run()
            let started=output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus,0)
            return String(decoding:started,as:UTF8.self)
        }
        XCTAssertTrue(try request("/mcp").contains(" 401 "))
        let phoneRoute = "/mobile/personal/sign-in-code"
        let phoneHeaders = ["Content-Type: application/json", "X-Forwarded-Proto: https"]
        let phoneBody = "{\"deviceId\":\"\(UUID().uuidString)\"}"
        XCTAssertTrue(try request(phoneRoute, phoneHeaders, body: phoneBody).contains(" 403 "))
        XCTAssertTrue(try request(phoneRoute, phoneHeaders + ["Authorization: Bearer test-mcp-only"],
                                  body: phoneBody).contains(" 403 "))
        XCTAssertTrue(try request(phoneRoute + "?token=test-mcp-only", phoneHeaders,
                                  body: phoneBody).contains(" 403 "))

        XCTAssertTrue(try request("/.well-known/oauth-protected-resource").contains(" 200 "))
        XCTAssertTrue(try request("/dots",nav).contains("Location: /personal/login"))
        XCTAssertTrue(try request("/sprite-studio/",nav).contains("return=/sprite-studio/"))
        XCTAssertTrue(try request("/sprite-studio/",["Sec-Fetch-Mode: navigate","Sec-Fetch-Dest: iframe"]).contains(" 403 "))
        let scriptHeaders = ["Sec-Fetch-Site: same-origin", "Sec-Fetch-Dest: script"]
        XCTAssertTrue(try request("/sprite-studio/studio.mjs",scriptHeaders).contains(" 401 "))
        XCTAssertTrue(try request("/sprite-studio/unlisted.js",scriptHeaders).contains(" 404 "))
        XCTAssertTrue(try request("/dots",["Sec-Fetch-Mode: cors", "Sec-Fetch-Dest: empty"]).contains(" 403 "))
        XCTAssertTrue(try request("/files/fixture.txt").contains("public fixture"))
        XCTAssertTrue(try request("/files/unlisted.txt").contains(" 404 "))
        XCTAssertTrue(try request("/files/private/nested.txt",nav).contains("return=/files/private/nested.txt"))
        let page = try request("/personal/login?return=%2Fdashboard%2F", nav)
        XCTAssertTrue(page.contains("style-src '\(NeoPersonalBrowser.loginStyleHash)'"))
        XCTAssertFalse(page.contains("'unsafe-inline'"))
        XCTAssertTrue(page.contains("content=\"width=device-width,initial-scale=1\""))
        XCTAssertTrue(page.contains("autocomplete=\"one-time-code\""))
        XCTAssertTrue(page.contains("name=\"return\" value=\"/dashboard/\""))
        let retry = try request("/personal/login?retry=1", nav)
        XCTAssertTrue(retry.contains("role=\"alert\""))
        XCTAssertTrue(retry.contains("aria-invalid=\"true\""))
        let signed=try request("/personal/login",nav+["Origin: https://my.neo.qili2.com","Content-Type: application/x-www-form-urlencoded"],
                               body:"code=012345&return=%2Fsprite-studio%2F")
        XCTAssertTrue(signed.contains("Location: /sprite-studio/"))
        let cookie=try XCTUnwrap(signed.split(whereSeparator: { $0.isNewline }).first(where:{$0.lowercased().hasPrefix("set-cookie:")})?
            .dropFirst("set-cookie: ".count).split(separator:";").first).description
        XCTAssertTrue(try request("/dots",["Cookie: "+cookie, "Sec-Fetch-Mode: cors", "Sec-Fetch-Dest: empty"]).contains(" 403 "))
        let owner = ["Cookie: "+cookie]
        let studio = try request("/sprite-studio/", owner + nav)
        XCTAssertTrue(studio.contains(" 200 "))
        XCTAssertTrue(studio.contains("Neo Sprite Studio"))
        XCTAssertTrue(studio.lowercased().contains("permissions-policy: camera=(self), microphone=()"))
        XCTAssertTrue(studio.contains("connect-src https://my.neo.qili2.com/sprite-studio/api/cutout"))
        XCTAssertTrue(try request("/sprite-studio", owner + nav).contains("Location: /sprite-studio/"))
        XCTAssertTrue(try request("/sprite-studio/", owner + nav, body:"image").contains(" 405 "))
        let concept = "/sprite-studio/api/concepts"
        let conceptHeaders = ["Origin: https://my.neo.qili2.com", "Sec-Fetch-Site: same-origin",
                              "X-Neo-Sprite-Processing: openai-concept-generate-v1", "Content-Type: image/png"]
        XCTAssertTrue(studio.contains("https://my.neo.qili2.com/sprite-studio/api/concepts/approve"))
        XCTAssertTrue(try request(concept, owner).contains(" 405 "))
        XCTAssertTrue(try request(concept, conceptHeaders, body:"fake-png").contains(" 401 "))
        XCTAssertTrue(try request(concept, owner + conceptHeaders + ["Origin: https://example.invalid"],
                                  body:"fake-png").contains(" 403 "))
        XCTAssertTrue(try request(concept+"?unexpected=1", owner+conceptHeaders, body:"fake").contains(" 404 "))
        let cutout = "/sprite-studio/api/cutout"
        let cutoutHeaders = ["Origin: https://my.neo.qili2.com", "Sec-Fetch-Site: same-origin",
                             "X-Neo-Sprite-Processing: cutout-v1", "Content-Type: image/png"]
        XCTAssertTrue(try request(cutout, owner).contains(" 405 "))
        XCTAssertTrue(try request(cutout, cutoutHeaders, body:"fake-png").contains(" 401 "))
        XCTAssertTrue(try request(cutout, owner + cutoutHeaders.filter{ !$0.hasPrefix("X-Neo") }, body:"fake").contains(" 403 "))
        XCTAssertTrue(try request(cutout, owner + cutoutHeaders + ["Origin: https://example.invalid"], body:"fake").contains(" 403 "))
        XCTAssertTrue(try request(cutout, owner + cutoutHeaders + ["Content-Type: text/plain"], body:"fake").contains(" 415 "))
        XCTAssertTrue(try request(cutout, owner + cutoutHeaders, body:"fake-png").contains(" 400 "))
        XCTAssertTrue(try request(cutout+"?unexpected=1", owner+cutoutHeaders, body:"fake").contains(" 404 "))
        XCTAssertTrue(try request("/sprite-studio/style.css", owner + ["Sec-Fetch-Site: same-origin", "Sec-Fetch-Dest: style"]).contains(" 200 "))
        XCTAssertTrue(try request("/sprite-studio/studio.mjs", owner + scriptHeaders).contains(" 200 "))
        XCTAssertTrue(try request("/sprite-studio/cartoon.mjs", owner + scriptHeaders).contains(" 200 "))
        for path in ["/sprite-studio/chibi.mjs", "/sprite-studio/chibi-sample.mjs"] {
            XCTAssertTrue(try request(path, scriptHeaders).contains(" 401 "))
            XCTAssertTrue(try request(path, owner + scriptHeaders).contains(" 200 "))
        }
        let face = "/sprite-studio/api/face-fit"
        let faceHeaders = ["Origin: https://my.neo.qili2.com", "Sec-Fetch-Site: same-origin",
                           "X-Neo-Sprite-Processing: face-fit-v1", "Content-Type: image/png"]
        XCTAssertTrue(studio.contains("https://my.neo.qili2.com/sprite-studio/api/face-fit"))
        XCTAssertTrue(try request(face, owner).contains(" 405 "))
        XCTAssertTrue(try request(face, faceHeaders, body:"fake-png").contains(" 401 "))
        XCTAssertTrue(try request(face, owner + cutoutHeaders, body:"fake-png").contains(" 403 "))
        XCTAssertTrue(try request(face, owner + faceHeaders, body:"fake-png").contains(" 400 "))
        XCTAssertTrue(try request(face+"?unexpected=1", owner+faceHeaders, body:"fake").contains(" 404 "))
        XCTAssertTrue(try request("/sprite-studio/studio.mjs", owner + scriptHeaders + ["Service-Worker: script"]).contains(" 403 "))
        XCTAssertTrue(try request("/sprite-studio/studio.mjs", owner + ["Sec-Fetch-Site: cross-site", "Sec-Fetch-Dest: script"]).contains(" 403 "))
        XCTAssertTrue(try request("/sprite-studio/%73tudio.mjs", owner + scriptHeaders).contains(" 404 "))
        let cap=try XCTUnwrap(auth.proof(cookie:cookie,refresh:false)?.capability)
        XCTAssertTrue(try request("/mcp",["Authorization: Bearer "+cap]).contains(" 401 "))
        XCTAssertTrue(try request("/dots/api/state",["Origin: https://my.neo.qili2.com","Cookie: "+cookie]).contains(" 403 "))
        XCTAssertTrue(try request("/dots/api/delete-archive", ["Origin: https://my.neo.qili2.com", "Cookie: "+cookie],
                                  body:"{}").contains(" 403 "))
        XCTAssertTrue(try request("/dots/api/delete-archive", ["Origin: null", "Cookie: "+cookie],
                                  body:"{}").contains(" 401 "))

        let csrf=try request("/dashboard/csrf",["Sec-Fetch-Site: same-origin","Cookie: "+cookie])
        XCTAssertTrue(csrf.contains(" 200 "))
        XCTAssertTrue(try request("/dots/api/logout",["Origin: null","Authorization: Seat "+cap],body:"{}").contains(" 200 "))
        XCTAssertTrue(try request("/dashboard/csrf",["Sec-Fetch-Site: same-origin","Cookie: "+cookie]).contains(" 401 "))
        XCTAssertTrue(try request("/sprite-studio/", owner + nav).contains(" 303 "))
        XCTAssertTrue(try request("/sprite-studio/studio.mjs", owner + scriptHeaders).contains(" 401 "))
        XCTAssertTrue(try request("/dots/api/state",["Origin: null","Authorization: Seat "+cap]).contains(" 401 "))
        clock.t = Date().timeIntervalSince1970
        let pairedHeaders = phoneHeaders + ["Authorization: Bearer " + mobileBearer]
        let deviceBody = "{\"deviceId\":\"\(deviceID)\"}"
        XCTAssertTrue(try request(phoneRoute, pairedHeaders, body: phoneBody).contains(" 403 "))
        XCTAssertTrue(try request(phoneRoute, pairedHeaders + ["Origin: https://my.neo.qili2.com"],
                                  body: deviceBody).contains(" 403 "))
        let phone = try request(phoneRoute, pairedHeaders, body: deviceBody)
        XCTAssertTrue(phone.contains(" 200 "))
        XCTAssertTrue(phone.lowercased().contains("cache-control: no-store"))
        let payload = try XCTUnwrap(phone.components(separatedBy: "\r\n\r\n").last)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let code = try XCTUnwrap(object["code"] as? String)
        XCTAssertTrue(code.count == 6)
        XCTAssertTrue((115...120).contains(object["expiresIn"] as? Int ?? 0))
        XCTAssertTrue(try request(phoneRoute, pairedHeaders, body: deviceBody).contains(" 503 "))
        let formHeaders = nav + ["Origin: https://my.neo.qili2.com", "Content-Type: application/x-www-form-urlencoded"]
        XCTAssertTrue(try request("/personal/login", formHeaders, body:"code=\(code)&return=%2Fdots")
            .contains("Location: /dots"))
        XCTAssertTrue(try request("/personal/login", formHeaders, body:"code=\(code)&return=%2Fdots")
            .contains("retry=1"))
        let actionHeaders = pairedHeaders + ["X-Neo-Mobile-Device: "+deviceID]
        XCTAssertTrue(try request("/mobile/actions/get-code", phoneHeaders,body:"{}").contains(" 403 "))
        let optIn = #"{"bindExisting":"true"}"#
        XCTAssertTrue(try request("/mobile/actions/get-code",
            phoneHeaders + ["X-Neo-Mobile-Device: "+deviceID], body:optIn).contains(" 403 "))
        XCTAssertTrue(try request("/mobile/actions/get-code",
            actionHeaders + ["Origin: https://my.neo.qili2.com"], body:optIn).contains(" 403 "))

        XCTAssertTrue(try request("/mobile/actions/dots-agents", phoneHeaders).contains(" 403 "))
        XCTAssertTrue(try request("/mobile/actions/dots-thread", phoneHeaders,body:"{}").contains(" 403 "))
        clock.t += 4
        XCTAssertTrue(try request("/mobile/actions/get-code",actionHeaders,body:"{}").contains(" 200 "))
        XCTAssertTrue(try request("/mobile/actions/get-code",actionHeaders,body:"{\"deviceId\":\"\(deviceID)\"}").contains(" 403 "))
        XCTAssertTrue(try request("/mobile/actions/dots-send",actionHeaders,body:"{}").contains(" 422 "))
        if let adapterTest = ProcessInfo.processInfo.environment["NEO_PERSONAL_ADAPTER_QA"] {
            try mint("012345",now:clock.t,at:otp)
            let p=Process(),output=Pipe()
            p.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/node")
            p.arguments=[adapterTest]
            var env=ProcessInfo.processInfo.environment
            env["NEO_DOTS_NATIVE_FIXTURE"]=String(port)
            env["NEO_DOTS_ADAPTER_PORT"]=String(port+1)
            env["NEO_DOTS_MOBILE_TEST_BEARER"]=mobileBearer
            env["NEO_DOTS_OWNER_TEST_BEARER"]="test-mcp-only"
            env["NEO_DOTS_MOBILE_TEST_DEVICE"]=deviceID

            env["NEO_DOTS_PRIVATE_UPSTREAM"]=root.appendingPathComponent("dots-upstream.key").path
            p.environment=env; p.standardOutput=output; p.standardError=output
            try p.run()
            let actual=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus,0,actual)
            XCTAssertTrue(actual.contains("actual native Gateway"))
            print(actual)
        }
    }

    func testSpriteStudioReleaseCanSwitchWithoutRestart() throws {
        let (parent, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("sprite-studio-web")
        let fallback = parent.appendingPathComponent("fallback")
        try Data("embedded".utf8).write(to: fallback)
        let read = { try NeoSpriteStudioRelease.asset("SpriteStudioApp", "mjs", limit: 200,
                                                      root: root, bundled: { fallback }) }
        XCTAssertEqual(try read(), Data("embedded".utf8))
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        let current = root.appendingPathComponent("current")
        for marker in ["a", "b"] {
            let id = String(repeating: marker, count: 64)
            let version = root.appendingPathComponent(id)
            try fm.createDirectory(at: version, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            let asset = version.appendingPathComponent("SpriteStudioApp.mjs")
            try store(marker, at: asset)
            try store(id, at: current)
            XCTAssertEqual(try read(), Data(marker.utf8))
        }
        try store("../escaped", at: current)
        XCTAssertThrowsError(try read(), "Malformed selector must fail closed")
        let id = String(repeating: "c", count: 64), link = root.appendingPathComponent(id)
        try fm.createSymbolicLink(at: link, withDestinationURL: parent)
        try store(id, at: current)
        XCTAssertThrowsError(try read(), "Symlink release must not be served")
    }

    @MainActor
    func testDotsComposerWithAuthenticatedChrome() async throws {
        let env = ProcessInfo.processInfo.environment
        func setting(_ key: String) -> String? { env[key] ?? env["TEST_RUNNER_" + key] }
        guard let qa = setting("NEO_DOTS_COMPOSER_QA"),
              let executable = setting("NEO_DOTS_RUST_NATIVE"),
              let importer = setting("NEO_DOTS_RUST_STORE") else {
            throw XCTSkip("Optional signed Dots composer fixture")
        }
        let (root, otp) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Clock(), auth = NeoPersonalBrowser(root: root, otp: otp, now: { clock.t })
        try mint("012345", now: clock.t, at: otp)
        try store(#"{"enabled":true,"publicFiles":[],"privateMounts":[]}"#, at: root.appendingPathComponent("policy.json"))
        let port = UInt16.random(in: 30000...49000)
        let bridge = root.appendingPathComponent("dots-upstream.key")
        try store(String(repeating: "e", count: 64), at: bridge)
        let server = MCPServer(name: "Dots test", version: "1", port: port,
                               personalBrowser: auth, personalAdapterPort: port + 1, fixtureLoopback: true)
        try server.start()
        defer { server.stop() }
        for _ in 0..<100 where !server.isRunning { try await Task.sleep(nanoseconds:20_000_000) }
        XCTAssertTrue(server.isRunning)
        let (status, report) = try await Task.detached {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/node")
            p.arguments = [qa, String(port), bridge.path]
            p.environment = env.merging(["NEO_DOTS_RUST_NATIVE": executable, "NEO_DOTS_RUST_STORE": importer],
                                        uniquingKeysWith: { _, added in added })
            p.standardOutput = out
            p.standardError = out
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return (p.terminationStatus, text)
        }.value
        XCTAssertEqual(status, 0, report)
        XCTAssertTrue(report.contains("PASS: native signed Dots composer"), report)
        print(report)
    }

    @MainActor
    func testSpriteStudioWithAuthenticatedChrome() async throws {
        let env = ProcessInfo.processInfo.environment
        func fixtureSetting(_ name: String) -> String? { env[name] ?? env["TEST_RUNNER_" + name] }
        guard let qa = fixtureSetting("NEO_SPRITE_STUDIO_QA"),
              let camera = fixtureSetting("NEO_SPRITE_STUDIO_QA_CAMERA"),
              let dots = fixtureSetting("NEO_DOTS_RUST_NATIVE"),
              let importer = fixtureSetting("NEO_DOTS_RUST_STORE"),
              let hosted = fixtureSetting("NEO_SPRITE_STUDIO_QA_OPENAI_PNG") else {
            throw XCTSkip("Optional authenticated Chromium, native Dots, and synthetic concept fixture")
        }
        let handoff = fixtureSetting("NEO_SPRITE_STUDIO_QA_HANDOFF") ?? ""
        let upload = fixtureSetting("NEO_SPRITE_STUDIO_QA_UPLOAD") ?? ""
        let gnmRoot = fixtureSetting("NEO_SPRITE_STUDIO_QA_GNM_ROOT").map { URL(fileURLWithPath: $0) }
        let releaseRoot = fixtureSetting("NEO_SPRITE_STUDIO_QA_RELEASE").map { URL(fileURLWithPath: $0) }
        let (root, otp) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Clock(), auth = NeoPersonalBrowser(root: root, otp: otp, now: { clock.t })
        try mint("012345", now: clock.t, at: otp)
        try store(#"{"enabled":true,"publicFiles":[],"privateMounts":[],"fileExposure":"existing-public"}"#,
                  at: root.appendingPathComponent("policy.json"))
        let port = UInt16.random(in: 30000...49000)
        let bridgeFile = root.appendingPathComponent("dots-upstream.key")
        try store(String(repeating: "e", count: 64), at: bridgeFile)
        let appearance = fixtureSetting("NEO_SPRITE_STUDIO_QA_APPEARANCE") == "1"
            ? NeoSpriteAppearanceStore(root: root.appendingPathComponent("sprite-appearance")) : nil
        let disposableRenderer = appearance == nil ? nil
            : NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: 176, height: 176), appearance: .robot, reduceMotion: true)
        if let disposableRenderer { appearance?.attach(disposableRenderer) }
        let server = MCPServer(name: "Sprite camera fixture", version: "1", port: port,
                               personalBrowser: auth, personalAdapterPort: port + 1, fixtureLoopback: true,
                               fixtureStudioGNMRoot: gnmRoot, fixtureStudioReleaseRoot: releaseRoot,
                               fixtureSpriteAppearance: appearance)
        try server.start()
        defer { server.stop() }
        for _ in 0..<100 where !server.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(server.isRunning)
        // The fit step builds the typed scene on the main actor, so do not
        // block that actor while waiting for the authenticated browser.
        let (status, report) = try await Task.detached {
            let runner = Process(), output = Pipe()
            runner.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/node")
            runner.arguments = [qa, String(port), camera, String(port + 1), dots, bridgeFile.path, hosted, handoff, upload]
            var runnerEnvironment = env
            runnerEnvironment["NEO_DOTS_RUST_STORE"] = importer
            if gnmRoot != nil { runnerEnvironment["NEO_SPRITE_STUDIO_QA_GNM"] = "1" }
            if let option = env["NEO_SPRITE_STUDIO_QA_APPEARANCE"] ?? env["TEST_RUNNER_NEO_SPRITE_STUDIO_QA_APPEARANCE"] {
                runnerEnvironment["NEO_SPRITE_STUDIO_QA_APPEARANCE"] = option
            }
            runner.environment = runnerEnvironment
            runner.standardOutput = output
            runner.standardError = output
            try runner.run()
            let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            runner.waitUntilExit()
            return (runner.terminationStatus, report)
        }.value
        XCTAssertEqual(status, 0, report)
        XCTAssertTrue(report.contains("PASS: authenticated Studio, synthetic camera, scoped Dots path, and approved 2D concept"), report)
        if gnmRoot != nil {
            XCTAssertTrue(report.contains("PASS: signed GNM"), report)
        }
        if let appearance, let disposableRenderer {
            let snapshot = appearance.snapshot()
            XCTAssertEqual(snapshot.revision, 2)
            XCTAssertNil(snapshot.activeSHA256)
            XCTAssertFalse(snapshot.canRevert)
            XCTAssertNil(disposableRenderer.scene?.rootNode.childNode(withName: "NeoSpriteVerifiedGNMHead", recursively: true))
            XCTAssertTrue(report.contains("PASS: owner Apply/Revert"), report)
        }
        print(report)
    }

    func testPublicFileHeadersPreserveTransportAndDoNotForwardCredentials() throws {
        let original="HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 1-3/16\r\nContent-Type: video/mp4\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 3\r\nSet-Cookie: never-forward=fixture\r\nService-Worker-Allowed: /\r\nContent-Security-Policy: default-src 'self'"
        let result=String(decoding:try XCTUnwrap(NeoPublicFileIsolation.rewrite(Data(original.utf8))),as:UTF8.self)
        XCTAssertTrue(result.contains("Content-Range: bytes 1-3/16"))
        XCTAssertTrue(result.contains("Access-Control-Allow-Origin: *"))
        XCTAssertTrue(result.contains("Content-Length: 3"))
        XCTAssertTrue(result.contains("default-src 'self'"))
        XCTAssertTrue(result.contains("sandbox allow-scripts"))
        XCTAssertFalse(result.contains("allow-same-origin"))
        XCTAssertFalse(result.contains("Set-Cookie"))
        XCTAssertFalse(result.contains("Service-Worker-Allowed"))
        XCTAssertNil(NeoPublicFileIsolation.rewrite(Data("invalid".utf8)))
    }

    @MainActor
    func testPublicPreservingFileGatewayWithAuthenticatedChrome() async throws {
        let env=ProcessInfo.processInfo.environment
        guard let qa=env["NEO_PUBLIC_FILE_QA"],let player=env["NEO_PUBLIC_MARKCUT_PLAYER"],
              let renderer=env["NEO_PUBLIC_MARKCUT_RENDERER"] else {throw XCTSkip("Optional real Chrome File Server fixture")}
        for rust in [false,true] {
            let (root,otp)=try fixture();defer{try? FileManager.default.removeItem(at:root)}
            let clock=Clock(),auth=NeoPersonalBrowser(root:root,otp:otp,now:{clock.t})
            try mint("012345",now:clock.t,at:otp)
            try store(#"{"enabled":true,"publicFiles":[],"privateMounts":[],"fileExposure":"existing-public"}"#,at:root.appendingPathComponent("policy.json"))
            let pub=root.appendingPathComponent("public"),markcut=root.appendingPathComponent("markcut")
            let movie=root.appendingPathComponent("demo")
            for path in [pub,markcut,movie]{try FileManager.default.createDirectory(at:path,withIntermediateDirectories:false)}
            let mounts=["markcut":markcut,"demo":movie]
            let manifestFile=root.appendingPathComponent("mounts.json")
            try JSONSerialization.data(withJSONObject:mounts.mapValues{$0.path}).write(to:manifestFile)
            var binary:(URL,URL)?
            if rust { binary=(URL(fileURLWithPath:try XCTUnwrap(env["NEO_PUBLIC_RUST_FILES"])),manifestFile) }
            let port=UInt16.random(in:30000...49000)
            let server=MCPServer(name:"File fixture",version:"1",port:port,personalBrowser:auth,personalAdapterPort:port+1,
                                 fixtureLoopback:true,fixtureFileMounts:mounts,fixtureRustFile:binary)
            server.setStaticFileRoot(pub);try server.start();defer{server.stop()}
            for _ in 0..<100 where !server.isRunning {try await Task.sleep(nanoseconds:20_000_000)}
            XCTAssertTrue(server.isRunning)
            let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/node")
            p.arguments=[qa,String(port),pub.path,movie.path,markcut.path,player,renderer,rust ? "rust":"swift"]
            p.standardOutput=out;p.standardError=out;try p.run()
            let report=String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            p.waitUntilExit();XCTAssertEqual(p.terminationStatus,0,report)
            XCTAssertTrue(report.contains("PASS: "+(rust ? "rust":"swift")),report)
            print(report)
        }
    }

    func testStudioLiveRouteIsSeparateAndReadOnly() throws {
        let entry = NeoSpriteStudioLive.entry
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nav = ["sec-fetch-mode":"navigate", "sec-fetch-dest":"document"]
        let fetch = ["sec-fetch-site":"same-origin", "sec-fetch-dest":"empty"]
        func get(_ method: String, _ path: String, _ headers: [String:String] = [:],
                 signedIn: Bool = false, target: String? = nil) -> NeoSpriteStudioLive.Reply {
            NeoSpriteStudioLive.reply(method: method, path: path, target: target ?? path, headers: headers,
                                      enabled: true, root: root) { _ in
                signedIn ? NeoPersonalBrowser.Proof(capability: "fixture", dashboardCSRF: "fixture", cookie: nil) : nil
            }
        }
        let guest = get("GET", entry, nav)
        XCTAssertEqual(guest.status, 303)
        XCTAssertTrue(guest.headers["Location"]?.contains("/sprite-studio/live/") == true)
        XCTAssertEqual(get("GET", entry + "face.task", fetch).status, 401)
        XCTAssertEqual(get("POST", entry, nav, signedIn: true).status, 405)
        XCTAssertEqual(get("GET", entry + "face.task", ["sec-fetch-site":"cross-site", "sec-fetch-dest":"empty"], signedIn: true).status, 403)
        XCTAssertEqual(get("GET", entry + "face.task", fetch.merging(["service-worker":"script"]) { _, v in v }, signedIn: true).status, 403)
        XCTAssertEqual(get("GET", entry + "../style.css", fetch, signedIn: true).status, 404)
        XCTAssertEqual(get("GET", entry + "index.html", nav, signedIn: true).status, 404)
        XCTAssertEqual(get("GET", entry + "face.task", fetch, signedIn: true, target: entry + "face.task?ignored=1").status, 404)
        XCTAssertEqual(get("GET", entry, nav, signedIn: true).status, 503)
        XCTAssertTrue(guest.headers["Content-Security-Policy"]?.contains("'wasm-unsafe-eval'") == true)
        XCTAssertTrue(guest.headers["Content-Security-Policy"]?.contains("worker-src 'none'") == true)
        XCTAssertFalse(guest.headers["Content-Security-Policy"]?.contains("api/") == true)
        XCTAssertEqual(guest.headers["Permissions-Policy"], "camera=(self), microphone=(), geolocation=()")
        let policy = NeoPersonalBrowser.Policy(enabled: true, publicFiles: [], privateMounts: [])
        XCTAssertEqual(NeoPersonalBrowser.loginTarget(NeoSpriteStudioLive.alias, policy: policy), entry)
        XCTAssertEqual(NeoPersonalBrowser.loginTarget(NeoSpriteStudioWeb.entry, policy: policy), NeoSpriteStudioWeb.entry)
    }

    @MainActor
    func testStudioLiveWithAuthenticatedCamera() async throws {
        let env = ProcessInfo.processInfo.environment
        func fixtureSetting(_ name: String) -> String? { env[name] ?? env["TEST_RUNNER_" + name] }
        guard let qa = fixtureSetting("NEO_SPRITE_LIVE_QA"),
              let camera = fixtureSetting("NEO_SPRITE_LIVE_CAMERA"),
              let assets = fixtureSetting("NEO_SPRITE_LIVE_ASSETS"),
              let output = fixtureSetting("NEO_SPRITE_LIVE_QA_OUTPUT") else {
            throw XCTSkip("Optional authenticated Chromium and synthetic camera fixture")
        }
        let (root, otp) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Clock(), auth = NeoPersonalBrowser(root: root, otp: otp, now: { clock.t })
        try mint("012345", now: clock.t, at: otp)
        try store(#"{"enabled":true,"publicFiles":[],"privateMounts":[],"fileExposure":"existing-public"}"#,
                  at: root.appendingPathComponent("policy.json"))
        let port = UInt16.random(in: 30000...49000)
        let server = MCPServer(name: "Studio Live Camera fixture", version: "1", port: port,
                               personalBrowser: auth, personalAdapterPort: port + 1, fixtureLoopback: true,
                               fixtureStudioLiveRoot: URL(fileURLWithPath: assets))
        try server.start()
        defer { server.stop() }
        for _ in 0..<100 where !server.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(server.isRunning)
        let (status, report) = try await Task.detached {
            let runner = Process(), log = Pipe()
            runner.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/node")
            runner.arguments = [qa, String(port), camera, output]
            runner.standardOutput = log
            runner.standardError = log
            try runner.run()
            let report = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            runner.waitUntilExit()
            return (runner.terminationStatus, report)
        }.value
        XCTAssertEqual(status, 0, report)
        XCTAssertTrue(report.contains("PASS: signed live camera head"), report)
        print(report)
    }

}
