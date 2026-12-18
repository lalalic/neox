import Foundation
import CryptoKit

extension NeoPersonalBrowser {
    private static let loginCSS = """
    :root{color-scheme:light;--bg:#edf1f6;--card:#fff;--text:#172740;--muted:#4b5b71;--line:#d5dce7;--field:#fbfcfe;--accent:#154b83;--hover:#103c6a;--focus:#1d65ad;--error:#842b2b;--error-bg:#fff4f2;--shadow:rgba(26,45,74,.12)}
    @media(prefers-color-scheme:dark){:root{color-scheme:dark;--bg:#101824;--card:#182335;--text:#edf3fa;--muted:#b8c7d8;--line:#526178;--field:#141e2e;--accent:#a8cef9;--hover:#c1dcfb;--focus:#a8cef9;--error:#ffc7bf;--error-bg:#42252a;--shadow:rgba(0,0,0,.24)}}
    *{box-sizing:border-box}
    body{margin:0;min-height:100vh;min-height:100dvh;display:grid;place-items:center;padding:24px 16px;background:var(--bg);color:var(--text);font:16px/1.55 system-ui,-apple-system,sans-serif}
    main{width:min(100%,448px);padding:clamp(24px,7vw,42px);background:var(--card);border:1px solid var(--line);border-radius:22px;box-shadow:0 14px 40px var(--shadow)}
    .brand{display:flex;align-items:center;gap:12px;font-weight:650}
    .mark{width:36px;height:36px;display:grid;place-items:center;border-radius:10px;background:var(--text);color:var(--card);font-size:18px;font-weight:750}
    h1{margin:26px 0 6px;font-size:clamp(1.7rem,6vw,2rem);line-height:1.15;letter-spacing:-.025em}
    .intro,.helper,footer{color:var(--muted)}
    .intro{margin:0 0 23px}
    label{display:block;margin-bottom:7px;font-size:.94rem;font-weight:650}
    input,button{display:block;width:100%;border-radius:10px;min-height:49px;font:inherit}
    input{padding:8px 12px;border:1px solid var(--line);background:var(--field);color:var(--text);font-size:1.25rem;font-variant-numeric:tabular-nums;letter-spacing:.12em}
    input:focus-visible,button:focus-visible{outline:3px solid var(--focus);outline-offset:3px}
    .helper{font-size:.84rem;margin:8px 0 20px}
    button{border:0;background:var(--accent);color:#fff;font-weight:700;cursor:pointer}
    button:hover{background:var(--hover)}
    @media(prefers-color-scheme:dark){button{color:#132742}}
    .error{color:var(--error);background:var(--error-bg);border-radius:10px;padding:10px 12px;font-size:.88rem;margin:0 0 16px}
    footer{margin-top:23px;border-top:1px solid var(--line);padding-top:16px;font-size:.83rem}
    """
    static let loginStyleHash = "sha256-" + Data(SHA256.hash(data: Data(loginCSS.utf8))).base64EncodedString()

    static func loginHTML(target: String, failed: Bool) -> String {
        let error = failed
            ? #"<p id="login-error" class="error" role="alert">That code is invalid or expired. Generate a new code and try again.</p>"#
            : ""
        let fieldState = failed ? #" aria-invalid="true" aria-describedby="login-error code-help""# : #" aria-describedby="code-help""#
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Sign in to Neo Personal</title>
        <style>\(loginCSS)</style>
        </head>
        <body>
        <main aria-labelledby="sign-in-title">
          <div class="brand"><span class="mark" aria-hidden="true">N</span> Neo Personal</div>
          <h1 id="sign-in-title">Sign in</h1>
          <p class="intro">Enter the one-time code generated on your Neo Master.</p>
          \(error)
          <form method="post" action="/personal/login">
            <input type="hidden" name="return" value="\(escapeHTML(target))">
            <label for="sign-in-code">Six-digit sign-in code</label>
            <input id="sign-in-code" name="code" type="text" inputmode="numeric" autocomplete="one-time-code"
                   pattern="[0-9]{6}" maxlength="6" required\(fieldState)>
            <p id="code-help" class="helper">The code expires after two minutes and can only be used once.</p>
            <button type="submit">Sign in</button>
          </form>
          <footer>One sign-in for your Neo Personal apps.</footer>
        </main>
        </body>
        </html>
        """
    }
}
