import Foundation
import CryptoKit

/// Owner-only launcher for the existing Neo Personal browser apps. This route
/// neither launches a job nor changes any individual app's access or URL.
enum NeoMiniAppsPage {
    static let entry = "/apps/"
    static let alias = "/apps"
    static var pageURL: URL { URL(string: NeoPersonalBrowser.origin + entry)! }

    struct Reply {
        let status: Int
        var body: Data? = nil
        var headers = security
    }

    private struct App {
        let title: String
        let detail: String
        let mark: String
        let color: String
        let path: String
    }

    private static let apps = [
        App(title: "画风工坊", detail: "原版 Frame Atlas 图鉴 · 文字与照片创作", mark: "画", color: "peach", path: NeoStyleWorkshop.entry),
        App(title: "数字人 Playground", detail: "生成口播、比较口型与数字人方案", mark: "人", color: "violet", path: DigitalHumanSite.entry),
        App(title: "Sprite Studio", detail: "设计自己的 3D 角色与形象", mark: "形", color: "mint", path: NeoSpriteStudioWeb.entry),
        App(title: "Studio Live", detail: "摄像头实时驱动角色与表情", mark: "动", color: "blue", path: NeoSpriteStudioLive.entry),
        App(title: "录制计划", detail: "规划拍摄镜头与采集素材", mark: "录", color: "amber", path: RecordingPlanSite.entry),
        App(title: "Neos", detail: "与个人智能体聊天、管理并行任务", mark: "N", color: "ink", path: "/dots"),
        App(title: "任务看板", detail: "查看 Neo 工作流与任务进展", mark: "表", color: "slate", path: "/dashboard/"),
    ]

    private static let css = """
    :root{color-scheme:light;--bg:#f5f6f8;--text:#172135;--muted:#596579;--line:#e1e5ec;--paper:#fff;--focus:#315ac8}
    @media(prefers-color-scheme:dark){:root{color-scheme:dark;--bg:#111827;--text:#eef2f9;--muted:#acb8cb;--line:#334155;--paper:#1b2536;--focus:#9eb7ff}}
    *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
    main{margin:auto;max-width:1040px;padding:clamp(24px,5vw,64px) clamp(16px,4vw,40px)}
    .brand{display:flex;align-items:center;gap:12px;font-weight:700;letter-spacing:.02em}
    .logo{display:grid;place-items:center;width:40px;height:40px;border-radius:13px;background:var(--text);color:var(--paper);font-size:21px;font-weight:800}
    h1{font-size:clamp(2rem,5vw,3rem);line-height:1.15;letter-spacing:-.045em;margin:42px 0 9px}
    .intro{color:var(--muted);font-size:1rem;margin:0 0 28px}
    .grid{list-style:none;padding:0;display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,280px),1fr));gap:14px;margin:0}
    .app{min-height:154px;display:flex;flex-direction:column;position:relative;padding:20px;border:1px solid var(--line);border-radius:18px;background:var(--paper);color:var(--text);text-decoration:none;transition:transform .16s,box-shadow .16s}
    .app:hover{transform:translateY(-2px);box-shadow:0 10px 24px rgba(22,34,58,.09)}
    .app:focus-visible{outline:3px solid var(--focus);outline-offset:3px}
    .symbol{display:grid;place-items:center;width:43px;height:43px;border-radius:13px;font-size:21px;font-weight:750;margin-bottom:14px;color:#1f2937}
    .peach{background:#ffdac9}.violet{background:#e5d9fa}.mint{background:#c9eee0}.blue{background:#cce4fb}.amber{background:#ffeab3}.ink{background:#d5dce8}.slate{background:#dce6ef}
    .name{font-size:1.04rem;letter-spacing:-.015em;font-weight:700;padding-right:22px}
    .description{font-size:.86rem;color:var(--muted);margin-top:4px}
    .arrow{position:absolute;top:22px;right:20px;color:var(--muted);font-size:20px}
    footer{margin-top:34px;color:var(--muted);font-size:.8rem;border-top:1px solid var(--line);padding-top:14px}
    @media(max-width:450px){h1{margin-top:32px}.app{min-height:122px;padding:16px 18px;display:grid;grid-template-columns:48px 1fr;align-content:center;column-gap:13px}.symbol{grid-row:1/3;margin:0}.name{padding-right:14px}.description{margin:0}.arrow{top:16px;right:16px}.grid{gap:10px}}
    @media(prefers-reduced-motion:reduce){.app{transition:none}.app:hover{transform:none}}
    """
    private static let styleHash = "sha256-" + Data(SHA256.hash(data: Data(css.utf8))).base64EncodedString()
    static let security = [
        "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY",
        "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Resource-Policy": "same-origin",
        "Content-Security-Policy": "default-src 'none'; style-src '\(styleHash)'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; worker-src 'none'",
        "Permissions-Policy": "camera=(), microphone=(), geolocation=()"
    ]

    static func owns(_ path: String, method: String, headers: [String: String]) -> Bool {
        path == entry || path == alias || (path == "/" && method == "GET" && NeoPersonalBrowser.navigation(headers))
    }

    static func page(_ path: String, method: String, headers: [String: String], enabled: Bool,
                     home: URL = NeoYPaths.layout.home, authenticate: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
        guard enabled else { return Reply(status: 404) }
        guard method == "GET", NeoPersonalBrowser.navigation(headers),
              headers["service-worker"] == nil else { return Reply(status: 403) }
        if path != entry {
            var response = Reply(status: 303)
            response.headers["Location"] = entry
            return response
        }
        guard let proof = authenticate(true) else {
            var response = Reply(status: 303)
            response.headers["Location"] = NeoPersonalBrowser.loginLocation(entry)
            return response
        }
        let installed = NeoMiniApp.all(home: home).map { App(title: $0.title, detail: $0.detail, mark: $0.mark, color: $0.color, path: $0.entry) }
        let cards = (installed + apps).map { app in
            """
            <li><a class="app" href="\(NeoPersonalBrowser.escapeHTML(app.path))">
              <span class="symbol \(NeoPersonalBrowser.escapeHTML(app.color))" aria-hidden="true">\(NeoPersonalBrowser.escapeHTML(app.mark))</span>
              <span class="name">\(NeoPersonalBrowser.escapeHTML(app.title))</span>
              <span class="description">\(NeoPersonalBrowser.escapeHTML(app.detail))</span>
              <span class="arrow" aria-hidden="true">↗</span></a></li>
            """
        }.joined()
        let html = """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Neo 小程序</title><style>\(css)</style></head><body>
        <main><header class="brand"><span class="logo" aria-hidden="true">N</span> Neo Personal</header>
        <h1>Neo 小程序</h1><p class="intro">一个入口，打开你的个人工具与创作工作台。</p>
        <nav aria-label="Neo 小程序"><ul class="grid">\(cards)</ul></nav>
        <footer>Neo Personal · 使用同一个登录会话。打开小程序不会自动执行任务。</footer>
        </main></body></html>
        """
        var response = Reply(status: 200, body: Data(html.utf8))
        response.headers["Set-Cookie"] = proof.cookie
        return response
    }
}
