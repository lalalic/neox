import Foundation
import XCTest
@testable import NeoY

private final class DashboardNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
        newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}

/// Agents Relay's own `/gateway-routes.json` (agents-relay rust/src/gateway_routes.rs).
let relayGatewayRoutes = #"""
{"schemaVersion":1,"service":"agents-relay",
 "ui":{"prefix":"/dashboard/","upstream":"/","jobLink":"/dashboard/#/jel/{scope}",
   "assets":["","index.html","dashboard.css","dashboard.js","dashboard-config.js","pwa.js","service-worker.js",
     "manifest.webmanifest","vendor/markdown-it.min.js","project-chart.js","project-chart.css",
     "icons/icon-180.png","icons/icon-192.png","icons/icon-512.png"]},
 "api":{"prefix":"/relay/api/","upstream":"/api/",
   "browser":{"GET":["version","jobs","job","job-chart","events","runtime-summary","status","usage","graphs",
       "graph-symbol","decision-audit","execution-router-rules","troubleshooter-qa"],
     "POST":["job-action","task-action","job-state","task-state","control","task-command","execution-report","router-test"],
     "PUT":["execution-router-rules","troubleshooter-qa"]},
   "bearer":{"GET":["events","mobile/jobs","mobile/job-jel","mobile/job-tasks","mobile/job-activity","mobile/events"],
     "POST":["mobile/job-cancel","mobile/job-pause","mobile/job-resume"]},
   "bearerRewrite":{"events":"mobile/job-history"},"historyOnly":["events"],
   "csrfAlways":["execution-report"],"streaming":["mobile/events"]},
 "events":{"path":"/relay/events","upstream":"/events"}}
"""#

final class UnifiedGatewayRouteTests: XCTestCase {
    override func setUp() {
        super.setUp()
        GatewayMountRegistry.shared.install(GatewayMount.parse(Data(relayGatewayRoutes.utf8), port: 8787))
    }

    func testRelayRouteListParsesAndBadListsFailClosed() throws {
        let mount = try XCTUnwrap(GatewayMount.parse(Data(relayGatewayRoutes.utf8), port: 8787))
        XCTAssertEqual(mount.jobLink, "/dashboard/#/jel/{scope}")
        XCTAssertTrue(mount.assets.contains("project-chart.js"))
        func mutated(_ change: (inout [String: Any]) -> Void) -> Data {
            var root = try! JSONSerialization.jsonObject(with: Data(relayGatewayRoutes.utf8)) as! [String: Any]
            change(&root); return try! JSONSerialization.data(withJSONObject: root)
        }
        func api(_ key: String, _ value: Any) -> Data {
            mutated { root in var api = root["api"] as! [String: Any]; api[key] = value; root["api"] = api }
        }
        func ui(_ key: String, _ value: Any) -> Data {
            mutated { root in var ui = root["ui"] as! [String: Any]; ui[key] = value; root["ui"] = ui }
        }
        for bad in [ui("prefix", "/"), ui("assets", ["../secret"]), ui("assets", ["/etc/passwd"]),
                    ui("jobLink", "https://evil.example/{scope}"), ui("jobLink", "/dashboard/{scope}/x"),
                    ui("upstream", "/../"), api("prefix", "/neo-model/"), api("upstream", "/admin"),
                    api("browser", ["GET": ["../admin"]]), api("bearer", ["PATCH": ["jobs"]]),
                    api("bearerRewrite", ["events": "../x"]),
                    mutated { $0["schemaVersion"] = 2 }, mutated { $0["events"] = ["path": "/orchestrator-chat/events", "upstream": "/events"] },
                    Data("not json".utf8)] {
            XCTAssertNil(GatewayMount.parse(bad, port: 8787))
        }
        XCTAssertNil(GatewayMount.parse(Data(relayGatewayRoutes.utf8), port: 0))
    }

    func testMissingOrBadMountConfigPublishesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gateway-mounts-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("gateway-mounts.json")
        let fixture = GatewayMount.parse(Data(relayGatewayRoutes.utf8), port: 8787)
        let missing = GatewayMountRegistry(config: config, mount: fixture)
        await missing.refresh()
        XCTAssertNil(missing.current, "Removing the config unpublishes the dashboard")
        for bad in [#"{"mounts":[{"port":0,"routes":"/gateway-routes.json"}]}"#,
                    #"{"mounts":[{"port":8787,"routes":"/../x"}]}"#,
                    #"{"mounts":[{"port":8787,"routes":"@evil.example/x"}]}"#, "nope"] {
            try Data(bad.utf8).write(to: config)
            let registry = GatewayMountRegistry(config: config, mount: fixture)
            await registry.refresh()
            XCTAssertNil(registry.current, bad)
        }
    }

    func testWithoutAMountNoDashboardRouteExistsButNeoRoutesDo() {
        for (method, path, browser, bearer) in [("GET", "/dashboard/", true, false), ("GET", "/relay/api/jobs", true, false),
                                                ("GET", "/relay/api/mobile/jobs", false, true), ("GET", "/relay/events", true, false)] {
            XCTAssertNil(UnifiedGatewayRoute.match(method: method, path: path, browserAuthorized: browser,
                                                   bearerAuthorized: bearer, mount: nil), path)
        }
        XCTAssertNil(UnifiedGatewayRoute.dashboardHandoffDestination(repo: "owner/neox", id: "767", mount: nil))
        XCTAssertEqual(UnifiedGatewayRoute.match(method: "POST", path: "/orchestrator-chat/messages", browserAuthorized: false,
                                                 bearerAuthorized: true, mount: nil)?.port, 8769)
    }

    func testAnotherPortAndAssetListComeFromTheServiceAlone() throws {
        let mount = try XCTUnwrap(GatewayMount.parse(Data(relayGatewayRoutes.replacingOccurrences(
            of: "\"icons/icon-512.png\"", with: "\"icons/icon-512.png\",\"new-panel.js\"").utf8), port: 9911))
        let route = UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/new-panel.js", browserAuthorized: true,
                                              bearerAuthorized: false, mount: mount)
        XCTAssertEqual(route?.port, 9911)
        XCTAssertEqual(route?.path, "/new-panel.js")
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/new-panel.js", browserAuthorized: true,
                                               bearerAuthorized: false))
        XCTAssertEqual(UnifiedGatewayRoute.match(method: "GET", path: "/relay/events", browserAuthorized: true,
                                                 bearerAuthorized: false, mount: mount)?.path, "/events")
    }
    func testNeosModelPoolsUseOneHostNeutralRoute() throws {
        let post = { (model: String) -> Data? in
            NeoDotsResponsesRoute.command(method: "POST", path: NeoDotsResponsesRoute.base,
                body: try? JSONSerialization.data(withJSONObject: ["model": model, "input": "hi"]),
                idempotencyKey: "k1")
        }
        for model in ["neo/dots", "neo/muses", "neo/duets", "neo/any-host2s"] {
            let data = try XCTUnwrap(post(model), model)
            let command = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(command["action"] as? String, "create")
            XCTAssertEqual((command["body"] as? [String: Any])?["model"] as? String, model)
            XCTAssertEqual(command["key"] as? String, "k1")
        }
        for model in ["neo/dot", "neo/s", "neo/Dots", "neo/a_bs", "neo/\(String(repeating: "a", count: 25))s",
                      "default/gpt-6.1-sol", "neo", "neo/dots/x"] {
            XCTAssertNil(post(model), model)
        }
        XCTAssertNotNil(NeoDotsResponsesRoute.command(method: "GET",
            path: NeoDotsResponsesRoute.base + "/resp_dots_" + String(repeating: "a", count: 48), body: nil, idempotencyKey: nil))
    }

    func testUnauthenticatedAndMethodEscalationFailClosed() {
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/", browserAuthorized: false, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/pending", browserAuthorized: true, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/orchestrator-chat/pending", browserAuthorized: false, bearerAuthorized: true))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/relay/api/mobile/job-cancel", browserAuthorized: true, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/mobile/jobs", browserAuthorized: true, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "PUT", path: "/relay/api/jobs", browserAuthorized: true, bearerAuthorized: true))
    }

    func testExecutionReportIsBrowserPostOnly() {
        let path = "/relay/api/execution-report"
        let report = UnifiedGatewayRoute.match(method: "POST", path: path, browserAuthorized: true, bearerAuthorized: false)
        XCTAssertEqual(report?.path, "/api/execution-report")
        XCTAssertTrue(report?.csrfAlways == true)
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: path, browserAuthorized: false, bearerAuthorized: true))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: path, browserAuthorized: false, bearerAuthorized: false))
        for method in ["GET", "PUT", "DELETE"] {
            XCTAssertNil(UnifiedGatewayRoute.match(method: method, path: path, browserAuthorized: true, bearerAuthorized: true))
        }
    }

    func testInAppJELIsNarrowBearerReadOnly() {
        let path="/relay/api/mobile/job-jel"
        XCTAssertEqual(UnifiedGatewayRoute.match(method:"GET",path:path,browserAuthorized:false,bearerAuthorized:true)?.path,"/api/mobile/job-jel")
        XCTAssertNil(UnifiedGatewayRoute.match(method:"GET",path:path,browserAuthorized:true,bearerAuthorized:false))
        XCTAssertNil(UnifiedGatewayRoute.match(method:"GET",path:path,browserAuthorized:false,bearerAuthorized:false))
        XCTAssertNil(UnifiedGatewayRoute.match(method:"POST",path:path,browserAuthorized:false,bearerAuthorized:true))
    }

    func testJELHandoffDestinationIsScopedAndNeverAnOpenRedirect() {
        XCTAssertEqual(UnifiedGatewayRoute.dashboardHandoffDestination(repo:nil,id:nil),"/dashboard/")
        XCTAssertEqual(UnifiedGatewayRoute.dashboardHandoffDestination(repo:"owner/neox",id:"767"),"/dashboard/#/jel/owner%2Fneox%7C767")
        for repo in ["//evil.example","https://evil.example","owner/../other","repo\r\nLocation: evil"] {
            XCTAssertNil(UnifiedGatewayRoute.dashboardHandoffDestination(repo:repo,id:"767"))
        }
        XCTAssertNil(UnifiedGatewayRoute.dashboardHandoffDestination(repo:"neox",id:nil))
        XCTAssertNil(UnifiedGatewayRoute.dashboardHandoffDestination(repo:"neox",id:"767|other"))
    }

    func testMobilePauseRecoverAreNarrowBearerOnlyRoutes() {
        for suffix in ["job-pause", "job-resume"] {
            let path = "/relay/api/mobile/" + suffix
            XCTAssertEqual(UnifiedGatewayRoute.match(method: "POST", path: path, browserAuthorized: false, bearerAuthorized: true)?.path, "/api/mobile/" + suffix)
            XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: path, browserAuthorized: true, bearerAuthorized: false))
            XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: path, browserAuthorized: false, bearerAuthorized: true))
        }
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/relay/api/control", browserAuthorized: false, bearerAuthorized: true))
    }

    func testUnauthenticatedDashboardNavigationRedirectsOnlyHtmlEntryPages() {
        for path in ["/dashboard/", "/dashboard/index.html"] {
            XCTAssertTrue(UnifiedGatewayRoute.needsDashboardLogin(method: "GET", path: path,
                browserAuthorized: false, bearerAuthorized: false))
            XCTAssertFalse(UnifiedGatewayRoute.needsDashboardLogin(method: "GET", path: path,
                browserAuthorized: true, bearerAuthorized: false))
            XCTAssertFalse(UnifiedGatewayRoute.needsDashboardLogin(method: "GET", path: path,
                browserAuthorized: false, bearerAuthorized: true))
        }
        for path in ["/dashboard/dashboard.js", "/dashboard/manifest.webmanifest", "/dashboard/../secret",
                     "/relay/api/jobs", "/dashboard/csrf", "/dashboard/login"] {
            XCTAssertFalse(UnifiedGatewayRoute.needsDashboardLogin(method: "GET", path: path,
                browserAuthorized: false, bearerAuthorized: false), path)
        }
        XCTAssertFalse(UnifiedGatewayRoute.needsDashboardLogin(method: "POST", path: "/dashboard/",
            browserAuthorized: false, bearerAuthorized: false))
    }

    func testRouteAllowlistAndPrivateLoopbackPorts() {
        let personal = UnifiedGatewayRoute.match(method: "POST", path: "/neo-model/v1/responses", browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(personal?.port, 8769)
        XCTAssertEqual(personal?.path, "/neo-model/v1/responses")
        XCTAssertTrue(personal?.requiresModelToken == true)
        XCTAssertTrue(personal?.streaming == true)
        for rejected in ["/neo-model/v1/models", "/neo-model/v1/responses/other", "/neo-model/v1/responses/../admin", "/neo-model/v1/%72esponses"] {
            XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: rejected, browserAuthorized: false, bearerAuthorized: true))
        }
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/neo-model/v1/responses", browserAuthorized: false, bearerAuthorized: true))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/neo-model/v1/responses", browserAuthorized: true, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/neo-model/v1/responses", browserAuthorized: false, bearerAuthorized: false))
        let model = UnifiedGatewayRoute.match(method: "POST", path: "/orchestrator-chat/messages", browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(model?.port, 8769)
        XCTAssertEqual(model?.path, "/orchestrator-chat/messages")
        XCTAssertTrue(model?.requiresModelToken == true)
        XCTAssertFalse(model?.streaming == true)
        let stream = UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/events", browserAuthorized: false, bearerAuthorized: true)
        XCTAssertTrue(stream?.streaming == true)
        let health = UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/health",
                                               browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(health?.port, 8769)
        let accepted = UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/apns",
            browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(accepted?.port, 8769)
        XCTAssertEqual(accepted?.path, "/orchestrator-chat/apns")
        XCTAssertTrue(accepted?.requiresModelToken == true)
        XCTAssertFalse(accepted?.streaming == true)
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/apns",
            browserAuthorized: true, bearerAuthorized: false))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/orchestrator-chat/apns",
            browserAuthorized: false, bearerAuthorized: true))
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/orchestrator-chat/health",
                                                browserAuthorized: true, bearerAuthorized: false))
        let dashboard = UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/", browserAuthorized: true, bearerAuthorized: false)
        XCTAssertEqual(dashboard?.path, "/")
        XCTAssertEqual(dashboard?.port, 8787)
        // The shared chart engine and the Job chart read behind the Workflow tab and the JEL.
        for asset in ["project-chart.js", "project-chart.css"] {
            XCTAssertEqual(UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/" + asset,
                browserAuthorized: true, bearerAuthorized: false)?.path, "/" + asset)
            XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/dashboard/" + asset,
                browserAuthorized: false, bearerAuthorized: false))
        }
        XCTAssertEqual(UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/job-chart",
            browserAuthorized: true, bearerAuthorized: false)?.path, "/api/job-chart")
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/relay/api/job-chart",
            browserAuthorized: true, bearerAuthorized: false))
        let relay = UnifiedGatewayRoute.match(method: "POST", path: "/relay/api/mobile/job-cancel", browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(relay?.path, "/api/mobile/job-cancel")
        XCTAssertFalse(relay?.requiresModelToken == true)
        let mobileEvents = UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/mobile/events",
            browserAuthorized: false, bearerAuthorized: true)
        XCTAssertEqual(mobileEvents?.path, "/api/mobile/events")
        XCTAssertEqual(mobileEvents?.port, 8787)
        XCTAssertTrue(mobileEvents?.streaming == true)
        XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/mobile/events",
            browserAuthorized: true, bearerAuthorized: false))
    }

    func testTraversalAndUnknownRoutesFailClosed() {
        for path in ["/dashboard/../admin", "/dashboard/%2e%2e/admin", "/dashboard//index.html", "/dashboard/.env", "/relay/api/../private", "/orchestrator-chat/admin", "/orchestrator-chat/messages/extra"] {
            XCTAssertNil(UnifiedGatewayRoute.match(method: "GET", path: path, browserAuthorized: true, bearerAuthorized: true), path)
        }
    }

    func testCookieSessionIsSeparateFromBearerAuthentication() {
        let store = UnifiedGatewayBrowserSessions()
        let (cookie, csrf) = store.login()
        XCTAssertTrue(cookie.contains("Secure; HttpOnly; SameSite=Strict"))
        let token = cookie.components(separatedBy: ";")[0]
        XCTAssertEqual(store.csrf(cookieHeader: token), csrf)
        XCTAssertNil(store.csrf(cookieHeader: "neo_gateway_session=wrong"))
        XCTAssertNil(store.csrf(cookieHeader: ""))
    }

    func testCanonicalMobileHistoryRouteGoesToTheServiceRedactedHistory() throws {
        let route = try XCTUnwrap(UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/events",
            browserAuthorized: false, bearerAuthorized: true))
        XCTAssertEqual(route.path, "/api/mobile/job-history", "Relay scopes and redacts device history")
        XCTAssertTrue(route.historyOnly)
        XCTAssertNil(UnifiedGatewayRoute.match(method: "POST", path: "/relay/api/events",
            browserAuthorized: false, bearerAuthorized: true))
        let browser = UnifiedGatewayRoute.match(method: "GET", path: "/relay/api/events",
            browserAuthorized: true, bearerAuthorized: false)
        XCTAssertEqual(browser?.path, "/api/events", "Existing browser session routing remains available")
        XCTAssertFalse(browser?.historyOnly == true)
        XCTAssertTrue(UnifiedGatewayMobileHistory.canReadCanonicalHistory("owner-token", masterToken: "owner-token", enrolledMobile: false))
        XCTAssertTrue(UnifiedGatewayMobileHistory.canReadCanonicalHistory("registered-mobile", masterToken: "owner-token", enrolledMobile: true))
        XCTAssertFalse(UnifiedGatewayMobileHistory.canReadCanonicalHistory("generic-oauth", masterToken: "owner-token", enrolledMobile: false))
        XCTAssertFalse(UnifiedGatewayMobileHistory.canReadCanonicalHistory(nil, masterToken: "owner-token", enrolledMobile: true))
        XCTAssertFalse(UnifiedGatewayMobileHistory.canReadCanonicalHistory("", masterToken: "owner-token", enrolledMobile: true))
        XCTAssertTrue(UnifiedGatewayMobileHistory.isMasterOwnerBearer("owner-token", masterToken: "owner-token"))
        XCTAssertFalse(UnifiedGatewayMobileHistory.isMasterOwnerBearer("oauth-token", masterToken: "owner-token"))
        XCTAssertFalse(UnifiedGatewayMobileHistory.isMasterOwnerBearer(nil, masterToken: "owner-token"))
    }

    func testPersistedCookieAndOneUseTicketSurviveOnlyAuthorizedGrant() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("dashboard-session-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:root)}
        let file=root.appendingPathComponent("sessions.json")
        try prepareOAuthFixtureConfig(root)
        let service=NeoYOAuthService(clientID:"fixture",consentToken:"test-only-master",stateURL:root.appendingPathComponent("oauth.json"))
        let principal=try XCTUnwrap(service.browserPrincipal("test-only-master",remember:true))
        XCTAssertGreaterThan(principal.expiresAt-Date().timeIntervalSince1970,29*86400)
        let store=UnifiedGatewayBrowserSessions()
        store.configure(file:file,operatorCredential:"test-only-master")
        let ticket=try XCTUnwrap(store.ticket(principal:principal))
        let session=try XCTUnwrap(store.redeem(ticket,validate:service.browserPrincipalIsActive))
        XCTAssertNil(store.redeem(ticket,validate:service.browserPrincipalIsActive))
        let cookie=String(session.cookie.split(separator:";")[0])
        let token=String(cookie.split(separator:"=")[1])
        XCTAssertFalse(String(decoding:try Data(contentsOf:file),as:UTF8.self).contains(token))
        let attrs=try FileManager.default.attributesOfItem(atPath:file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue,0o600)
        let reopened=UnifiedGatewayBrowserSessions()
        reopened.configure(file:file,operatorCredential:"test-only-master")
        XCTAssertEqual(reopened.csrf(cookieHeader:cookie,validate:service.browserPrincipalIsActive),session.csrf)
        let second=try XCTUnwrap(reopened.login(principal:principal))
        XCTAssertTrue(reopened.logout(cookieHeader:cookie))
        XCTAssertNil(reopened.csrf(cookieHeader:cookie,validate:service.browserPrincipalIsActive))
        let rotated=UnifiedGatewayBrowserSessions()
        rotated.configure(file:file,operatorCredential:"changed-master")
        XCTAssertNil(rotated.csrf(cookieHeader:second.cookie,validate:service.browserPrincipalIsActive))
    }

    @MainActor
    func testActualGatewayTicketExchangeAndCookieAuthorization() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("neo-dashboard-http-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:root)}
        let port:UInt16=59842
        let origin="http://127.0.0.1:\(port)"
        let server=MCPServer(name:"dashboard-auth-fixture",port:port)
        let master="test-only-dashboard-master"
        server.setPrivilegedAccessToken(master)
        try prepareOAuthFixtureConfig(root)
        server.configureOAuth(clientID:"fixture",consentToken:master,stateURL:root.appendingPathComponent("oauth.json"))
        try server.start();defer{server.stop()}
        try await NeoYSleep.sleep(for:.milliseconds(200))
        let config=URLSessionConfiguration.ephemeral;config.httpShouldSetCookies=false
        let session=URLSession(configuration:config,delegate:DashboardNoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        func call(_ method:String,_ path:String,headers:[String:String]=[:],body:Data?=nil) async throws -> (HTTPURLResponse,Data) {
            var request=URLRequest(url:try XCTUnwrap(URL(string:origin+path)))
            request.httpMethod=method;request.timeoutInterval=5;request.httpBody=body
            for (key,value) in headers{request.setValue(value,forHTTPHeaderField:key)}
            let (data,response)=try await session.data(for:request)
            return (try XCTUnwrap(response as? HTTPURLResponse),data)
        }
        let anonymous=try await call("POST","/dashboard/ticket")
        XCTAssertEqual(anonymous.0.statusCode,401)
        let approved=try await call("POST","/dashboard/ticket",headers:["Authorization":"Bearer "+master])
        XCTAssertEqual(approved.0.statusCode,200)
        XCTAssertEqual(approved.0.value(forHTTPHeaderField:"Cache-Control"),"no-store")
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:approved.1) as? [String:Any])
        let ticket=try XCTUnwrap(json["ticket"] as? String)
        let body=Data(("ticket="+ticket).utf8)
        let wrong=try await call("POST","/dashboard/connect",headers:["Origin":"https://untrusted.example","Content-Type":"application/x-www-form-urlencoded"],body:body)
        XCTAssertEqual(wrong.0.statusCode,401)
        let form=["Origin":origin,"Content-Type":"application/x-www-form-urlencoded"]
        let exchanged=try await call("POST","/dashboard/connect",headers:form,body:body)
        XCTAssertEqual(exchanged.0.statusCode,303)
        let cookie=String(try XCTUnwrap(exchanged.0.value(forHTTPHeaderField:"Set-Cookie")).split(separator:";")[0])
        let scopedTicket=try await call("POST","/dashboard/ticket",headers:["Authorization":"Bearer "+master])
        let scopedJSON=try XCTUnwrap(JSONSerialization.jsonObject(with:scopedTicket.1) as? [String:Any])
        let scoped=try XCTUnwrap(scopedJSON["ticket"] as? String)
        let scopedExchange=try await call("POST","/dashboard/connect",headers:form,body:Data(("ticket="+scoped+"&repo=owner%2Fneox&id=767").utf8))
        XCTAssertEqual(scopedExchange.0.statusCode,303)
        XCTAssertEqual(scopedExchange.0.value(forHTTPHeaderField:"Location"),"/dashboard/#/jel/owner%2Fneox%7C767")
        let replay=try await call("POST","/dashboard/connect",headers:form,body:body)
        XCTAssertEqual(replay.0.statusCode,401)
        let auth=try await call("GET","/dashboard/csrf",headers:["Cookie":cookie])
        XCTAssertEqual(auth.0.statusCode,200)
        let csrf=try XCTUnwrap((JSONSerialization.jsonObject(with:auth.1) as? [String:Any])?["csrf"] as? String)
        // The private report route must never be reachable by anonymous,
        // bearer-only, cross-origin, or missing-CSRF browser callers.
        let reportPath="/relay/api/execution-report?job=999999999999&repo=fixture"
        let anonymousReport=try await call("POST",reportPath,headers:["X-Relay-Report":"1"])
        XCTAssertEqual(anonymousReport.0.statusCode,401)
        let bearerReport=try await call("POST",reportPath,headers:["Authorization":"Bearer "+master])
        XCTAssertEqual(bearerReport.0.statusCode,404)
        let noCSRF=try await call("POST",reportPath,headers:["Cookie":cookie,"Origin":origin])
        XCTAssertEqual(noCSRF.0.statusCode,403)
        let wrongOrigin=try await call("POST",reportPath,headers:["Cookie":cookie,"Origin":"https://untrusted.example","X-Neo-CSRF":csrf])
        XCTAssertEqual(wrongOrigin.0.statusCode,403)
        let mixedNoCSRF=try await call("POST",reportPath,headers:["Cookie":cookie,"Authorization":"Bearer "+master,"Origin":origin])
        XCTAssertEqual(mixedNoCSRF.0.statusCode,403)
        let logout=try await call("POST","/dashboard/logout",headers:["Cookie":cookie,"X-Neo-CSRF":csrf,"Origin":origin])
        XCTAssertEqual(logout.0.statusCode,204)
        let revoked=try await call("GET","/dashboard/csrf",headers:["Cookie":cookie])
        XCTAssertEqual(revoked.0.statusCode,401)
    }
}
