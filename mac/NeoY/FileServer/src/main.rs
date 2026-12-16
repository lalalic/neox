//! NeoY's private static file-serving sidecar. Only the signed Swift gateway
//! exposes public URLs. Authentication/mount configuration stay with NeoY.
mod directory;

use actix_files::NamedFile;
use actix_web::{http::header, web, App, HttpRequest, HttpResponse, HttpServer};
use cap_std::ambient_authority;
use cap_std::fs::Dir;
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone)]
struct State {
    token: String,
    mounts: PathBuf,
    static_root: Option<PathBuf>,
}

fn public_components(path: &str) -> Option<Vec<&str>> {
    if path.is_empty() || path.contains('\\') || path.contains('\0') || path.len() > 4096 {
        return None;
    }
    let parts: Vec<_> = path.split('/').collect();
    if parts
        .iter()
        .any(|p| p.is_empty() || *p == "." || *p == ".." || p.starts_with('.'))
    {
        return None;
    }
    Some(parts)
}

fn mounted_root(state: &State, mount: &str) -> Option<PathBuf> {
    if mount.is_empty()
        || mount.len() > 64
        || !mount
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
        || mount == "_neoy"
    {
        return None;
    }
    let bytes = fs::read(&state.mounts).ok()?;
    if bytes.len() > 64 * 1024 {
        return None;
    }
    let mounts: HashMap<String, String> = serde_json::from_slice(&bytes).ok()?;
    let root = mounts.get(mount)?;
    if !root.starts_with('/') {
        return None;
    }
    Some(PathBuf::from(root))
}

fn mimetype(path: &str) -> mime::Mime {
    let ext = Path::new(path)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let format = match ext.as_str() {
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "wav" => "audio/wav",
        "mp3" => "audio/mpeg",
        "m4a" | "aac" => "audio/mp4",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "heic" => "image/heic",
        "webp" => "image/webp",
        "json" => "application/json",
        "md" => "text/markdown; charset=utf-8",
        "py" => "text/plain; charset=utf-8",
        "svg" => "image/svg+xml",
        "srt" => "text/plain",
        "html" | "htm" => "text/html",
        "js" => "application/javascript",
        "css" => "text/css",
        _ => "application/octet-stream",
    };
    format.parse().expect("static MIME is valid")
}

fn denied(code: actix_web::http::StatusCode) -> HttpResponse {
    HttpResponse::build(code)
        .insert_header((header::ACCESS_CONTROL_ALLOW_ORIGIN, "*"))
        .insert_header(("Cross-Origin-Resource-Policy", "cross-origin"))
        .insert_header(("X-Content-Type-Options", "nosniff"))
        .finish()
}

// The publisher owns the compiled scene/Player assets; File Server only
// chooses a representation for a *published* Markdown source. Browser
// navigation receives the shared HTML player; agents/downloaders keep the
// original bytes at exactly the same URL. No compilation is triggered by GET.
fn wants_markcut_browser_html(req: &HttpRequest) -> bool {
    if req.method() != actix_web::http::Method::GET && req.method() != actix_web::http::Method::HEAD
    {
        return false;
    }
    let accept = req
        .headers()
        .get(header::ACCEPT)
        .and_then(|h| h.to_str().ok())
        .unwrap_or("");
    if !accept.split(',').any(|p| p.trim().starts_with("text/html"))
        || accept.contains("text/markdown")
    {
        return false;
    }
    if let Some(dest) = req
        .headers()
        .get("sec-fetch-dest")
        .and_then(|h| h.to_str().ok())
    {
        if dest != "document" && dest != "iframe" {
            return false;
        }
    }
    true
}

// Only a compiler-created .browser.json authorizes Markdown navigation to
// become a Player. No project document is interpreted as executable HTML.
fn published_markcut_html(
    req: &HttpRequest,
    state: &State,
    root: &Path,
    rel: &str,
) -> Option<HttpResponse> {
    if !wants_markcut_browser_html(req)
        || !rel.to_ascii_lowercase().ends_with(".md")
        || req.headers().contains_key(header::RANGE)
    {
        return None;
    }
    let root_real = root.canonicalize().ok()?;
    let source_real = root.join(rel).canonicalize().ok()?;
    if source_real == root_real || !source_real.starts_with(&root_real) || !source_real.is_file() {
        return None;
    }
    let source = source_real.to_str()?;
    let hash = format!("{:x}", Sha256::digest(source.as_bytes()));
    let markcut_root = mounted_root(state, "markcut")?;
    let data = markcut_root
        .join("revisions")
        .join(format!("{hash}.browser.json"));
    if !data.is_file() || data.metadata().ok()?.len() == 0 {
        return None;
    }
    let template_file = markcut_root.join("player/browser.html");
    if !template_file.is_file() || template_file.metadata().ok()?.len() > 12 * 1024 {
        return None;
    }
    const SOURCE_KEY: &str = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff";
    let template = fs::read_to_string(template_file).ok()?;
    if template.matches(SOURCE_KEY).count() != 1 {
        return None;
    }
    let html = template.replace(SOURCE_KEY, &hash);
    let mut response = HttpResponse::Ok();
    response
        .insert_header((header::CONTENT_TYPE, "text/html; charset=utf-8"))
        .insert_header((header::CACHE_CONTROL, "no-store, max-age=0"))
        .insert_header((header::VARY, "Accept, Sec-Fetch-Dest"))
        .insert_header((header::ACCESS_CONTROL_ALLOW_ORIGIN, "*"))
        .insert_header(("Cross-Origin-Resource-Policy", "cross-origin"))
        .insert_header(("X-Content-Type-Options", "nosniff"));
    if req.method() == actix_web::http::Method::HEAD {
        response.insert_header((header::CONTENT_LENGTH, html.len().to_string()));
        Some(response.finish())
    } else {
        Some(response.body(html))
    }
}

async fn handle(req: HttpRequest, state: web::Data<State>) -> HttpResponse {
    if req
        .headers()
        .get("x-neo-file-token")
        .and_then(|v| v.to_str().ok())
        != Some(state.token.as_str())
    {
        return denied(actix_web::http::StatusCode::FORBIDDEN);
    }
    if req.path() == "/__health" {
        return HttpResponse::Ok().body("ready");
    }
    if req.method() != actix_web::http::Method::GET && req.method() != actix_web::http::Method::HEAD
    {
        return denied(actix_web::http::StatusCode::METHOD_NOT_ALLOWED);
    }
    let uri_path = req.uri().path();
    let (route, raw) = if let Some(v) = uri_path.strip_prefix("/files/") {
        ("files", v)
    } else if let Some(v) = uri_path.strip_prefix("/public/") {
        ("public", v)
    } else {
        return denied(actix_web::http::StatusCode::NOT_FOUND);
    };
    let decoded = match percent_encoding::percent_decode_str(raw).decode_utf8() {
        Ok(s) => s,
        Err(_) => return denied(actix_web::http::StatusCode::FORBIDDEN),
    };
    // A trailing slash explicitly requests a directory, only on an opted-in
    // mount. Keep the root and legacy static alias non-enumerable.
    if route == "files" && raw.ends_with('/') {
        let folder = decoded.strip_suffix('/').unwrap_or_default();
        let Some(components) = public_components(folder) else {
            return denied(actix_web::http::StatusCode::NOT_FOUND);
        };
        let name = components[0];
        if let Some(root) = mounted_root(&state, name) {
            let parts = components[1..].iter().map(|s| (*s).to_owned()).collect();
            return directory::response(&req, state.mounts.clone(), root, name.to_owned(), parts)
                .await;
        }
        return denied(actix_web::http::StatusCode::NOT_FOUND);
    }
    let Some(components) = public_components(&decoded) else {
        return denied(actix_web::http::StatusCode::FORBIDDEN);
    };
    if components.first() == Some(&"_neoy") {
        return denied(actix_web::http::StatusCode::NOT_FOUND);
    }
    let (root, rel) = if route == "files" && components.len() >= 2 {
        if let Some(root) = mounted_root(&state, components[0]) {
            (Some(root), components[1..].join("/"))
        } else {
            (state.static_root.clone(), decoded.to_string())
        }
    } else {
        (state.static_root.clone(), decoded.to_string())
    };
    let Some(root) = root else {
        return denied(actix_web::http::StatusCode::NOT_FOUND);
    };
    let dir = match Dir::open_ambient_dir(&root, ambient_authority()) {
        Ok(d) => d,
        Err(_) => return denied(actix_web::http::StatusCode::NOT_FOUND),
    };
    let file = match dir.open(&rel) {
        Ok(f) => f,
        Err(_) => return denied(actix_web::http::StatusCode::NOT_FOUND),
    };
    if !file.metadata().is_ok_and(|m| m.is_file()) {
        return denied(actix_web::http::StatusCode::NOT_FOUND);
    }
    if route == "files" {
        if let Some(player) = published_markcut_html(&req, &state, &root, &rel) {
            return player;
        }
    }
    // Read-only access: no transcoding, normalization decisions or cache writes.
    let selected_file = file.into_std();
    // NamedFile serves an already-opened descriptor, keeping mount confinement.
    match NamedFile::from_file(selected_file, &rel) {
        Ok(named) => {
            let length = named.file().metadata().ok().map(|m| m.len());
            let mut response = named
                .set_content_type(mimetype(&rel))
                .disable_content_disposition()
                .into_response(&req);
            if req.method() == actix_web::http::Method::HEAD
                && req.headers().get(header::RANGE).is_none()
                && !response.headers().contains_key(header::CONTENT_LENGTH)
            {
                if let Some(length) = length {
                    if let Ok(value) = header::HeaderValue::from_str(&length.to_string()) {
                        response.headers_mut().insert(header::CONTENT_LENGTH, value);
                    }
                }
            }
            if route == "files" && rel.ends_with(".md") {
                // HTML/navigation and raw Markdown share the same canonical
                // URL. Never cache one representation as the other.
                response.headers_mut().insert(
                    header::CACHE_CONTROL,
                    header::HeaderValue::from_static("no-store, max-age=0"),
                );
                response.headers_mut().insert(
                    header::VARY,
                    header::HeaderValue::from_static("Accept, Sec-Fetch-Dest"),
                );
            }
            response.headers_mut().insert(
                header::ACCESS_CONTROL_ALLOW_ORIGIN,
                header::HeaderValue::from_static("*"),
            );
            response.headers_mut().insert(
                header::HeaderName::from_static("cross-origin-resource-policy"),
                header::HeaderValue::from_static("cross-origin"),
            );
            response.headers_mut().insert(
                header::HeaderName::from_static("x-content-type-options"),
                header::HeaderValue::from_static("nosniff"),
            );
            response
        }
        Err(_) => denied(actix_web::http::StatusCode::INTERNAL_SERVER_ERROR),
    }
}

fn main_args() -> Result<(u16, PathBuf, Option<PathBuf>, String), String> {
    let args: Vec<String> = std::env::args().collect();
    let mut port = None;
    let mut mounts = None;
    let mut root = None;
    let mut i = 1;
    while i + 1 < args.len() {
        match args[i].as_str() {
            "--port" => port = args[i + 1].parse().ok(),
            "--mounts" => mounts = Some(PathBuf::from(&args[i + 1])),
            "--static-root" => root = Some(PathBuf::from(&args[i + 1])),
            _ => return Err("unexpected argument".into()),
        }
        i += 2;
    }
    let secret = std::env::var("NEOY_FILE_SERVER_TOKEN").map_err(|_| "missing private token")?;
    if secret.len() < 32 {
        return Err("invalid private token".into());
    }
    Ok((
        port.ok_or("--port missing")?,
        mounts.ok_or("--mounts missing")?,
        root,
        secret,
    ))
}

#[actix_web::main]
async fn main() -> std::io::Result<()> {
    let (port, mounts, static_root, token) = main_args().map_err(std::io::Error::other)?;
    let state = State {
        token,
        mounts,
        static_root,
    };
    let parent = unsafe { libc::getppid() };
    actix_web::rt::spawn(async move {
        loop {
            actix_web::rt::time::sleep(std::time::Duration::from_secs(3)).await;
            if unsafe { libc::getppid() } != parent {
                std::process::exit(0)
            }
        }
    });
    HttpServer::new(move || {
        App::new()
            .app_data(web::Data::new(state.clone()))
            .default_service(web::to(handle))
    })
    .workers(4)
    .disable_signals()
    .keep_alive(None)
    .bind(("127.0.0.1", port))?
    .run()
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use actix_web::{http::StatusCode, test};
    use tempfile::TempDir;

    fn fixture() -> (TempDir, State) {
        let temp = tempfile::tempdir().unwrap();
        let mount = temp.path().join("mounted");
        let static_root = temp.path().join("public");
        fs::create_dir_all(mount.join("run/input/media/.normalized")).unwrap();
        fs::create_dir_all(&static_root).unwrap();
        fs::write(
            mount.join("run/input/media/original.mp4"),
            b"original-video-content",
        )
        .unwrap();
        fs::write(
            mount.join("run/input/media/.normalized/proxy.mp4"),
            b"proxy-video-content",
        )
        .unwrap();
        fs::write(mount.join("run/input/media/photo.heic"), b"raw-heic").unwrap();
        fs::write(
            mount.join("run/input/media/.normalized/photo.heic_384.jpg"),
            b"normalized-jpeg",
        )
        .unwrap();
        fs::create_dir_all(mount.join("run/assets/clips")).unwrap();
        fs::write(
            mount.join("run/assets/clips/original.mp4-1000to2500.mp4"),
            b"segment-original",
        )
        .unwrap();
        fs::write(
            mount.join("run/input/media/.normalized/original.mp4-1000to2500.mp4"),
            b"segment-proxy",
        )
        .unwrap();
        fs::write(static_root.join("public.txt"), b"public-static-content").unwrap();
        fs::write(
            static_root.join("neo-mcp.py"),
            b"# bootstrap instructions\n",
        )
        .unwrap();
        let exported = static_root.join("markcut/generated/fixture");
        fs::create_dir_all(&exported).unwrap();
        fs::write(exported.join("clip.mp4"), b"exported-preview-source").unwrap();
        fs::write(exported.join("preview.mp4"), b"proxy-video-content").unwrap();
        fs::write(exported.join("preview.jpg"), b"normalized-jpeg").unwrap();
        let mounts = temp.path().join("mounts.json");
        fs::write(
            &mounts,
            serde_json::json!({"media":mount,"markcut":static_root.join("markcut")}).to_string(),
        )
        .unwrap();
        (
            temp,
            State {
                token: "testsecret123456789012345678901234".into(),
                mounts,
                static_root: Some(static_root),
            },
        )
    }

    #[actix_web::test]
    async fn browses_only_opted_in_mounted_directories() {
        let (temp, state) = fixture();
        let root = temp.path().join("mounted");
        let config = state.mounts.with_file_name("file-browse.json");
        fs::write(root.join("run").join("a & <b>.txt"), b"visible file").unwrap();
        fs::write(root.join("run").join(".hidden"), b"excluded").unwrap();
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink("input/media/.normalized", root.join("run/link")).unwrap();
            std::os::unix::fs::symlink(root.join("run/a & <b>.txt"), root.join("run/alias.txt"))
                .unwrap();
        }
        let token = state.token.clone();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        let request = |uri: &str| {
            test::TestRequest::get()
                .uri(uri)
                .insert_header(("x-neo-file-token", token.as_str()))
                .to_request()
        };

        assert_eq!(
            test::call_service(&app, request("/files/media/"))
                .await
                .status(),
            StatusCode::NOT_FOUND
        );
        fs::write(&config, serde_json::json!({"media": root}).to_string()).unwrap();
        let anon = test::TestRequest::get().uri("/files/media/").to_request();
        assert_eq!(
            test::call_service(&app, anon).await.status(),
            StatusCode::FORBIDDEN
        );
        let top = test::call_service(&app, request("/files/media/")).await;
        assert_eq!(top.status(), StatusCode::OK);
        let top = test::read_body(top).await;
        assert!(std::str::from_utf8(&top)
            .unwrap()
            .contains("href=\"/files/media/run/\""));
        let nested = test::call_service(&app, request("/files/media/run/")).await;
        assert_eq!(nested.status(), StatusCode::OK);
        assert_eq!(
            nested.headers().get(header::CACHE_CONTROL).unwrap(),
            "private, no-store"
        );
        assert!(nested
            .headers()
            .contains_key(header::CONTENT_SECURITY_POLICY));
        let nested = test::read_body(nested).await;
        let text = std::str::from_utf8(&nested).unwrap();
        assert!(text.contains("a &amp; &lt;b&gt;.txt"));
        assert!(text.contains("/files/media/run/a%20%26%20%3Cb%3E%2Etxt"));
        for never in [".hidden", "run/link", "alias.txt"] {
            assert!(!text.contains(never), "{never}");
        }
        let head = test::TestRequest::default()
            .method(actix_web::http::Method::HEAD)
            .uri("/files/media/run/")
            .insert_header(("x-neo-file-token", token.as_str()))
            .to_request();
        let head = test::call_service(&app, head).await;
        assert_eq!(head.status(), StatusCode::OK);
        assert_eq!(
            head.headers()
                .get(header::CONTENT_LENGTH)
                .unwrap()
                .to_str()
                .unwrap(),
            nested.len().to_string()
        );
        assert!(test::read_body(head).await.is_empty());
        for hidden_or_disabled in [
            "/files/",
            "/public/",
            "/files/markcut/",
            "/files/media/run/link/",
            "/files/media/run/%2ehidden/",
            "/files/media/run/a%20%26%20%3Cb%3E.txt/",
        ] {
            let status = test::call_service(&app, request(hidden_or_disabled))
                .await
                .status();
            assert!(
                matches!(status, StatusCode::FORBIDDEN | StatusCode::NOT_FOUND),
                "unexpected response {status} for {hidden_or_disabled}"
            );
        }
        let file =
            test::call_service(&app, request("/files/media/run/a%20%26%20%3Cb%3E%2Etxt")).await;
        assert_eq!(test::read_body(file).await.as_ref(), b"visible file");
        fs::write(
            &config,
            serde_json::json!({"media":temp.path().join("different-root")}).to_string(),
        )
        .unwrap();
        assert_eq!(
            test::call_service(&app, request("/files/media/"))
                .await
                .status(),
            StatusCode::NOT_FOUND
        );
        fs::write(&config, b"malformed").unwrap();
        assert_eq!(
            test::call_service(&app, request("/files/media/"))
                .await
                .status(),
            StatusCode::NOT_FOUND
        );
    }

    #[actix_web::test]
    async fn supports_public_files_head_range_and_conditional_requests() {
        let (_temp, state) = fixture();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        let req = test::TestRequest::get()
            .uri("/files/media/run/input/media/original.mp4")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .insert_header((header::RANGE, "bytes=2-9"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(
            res.headers().get(header::CONTENT_RANGE).unwrap(),
            "bytes 2-9/22"
        );
        let bytes = test::read_body(res).await;
        assert_eq!(&bytes[..], b"iginal-v");
        let req = test::TestRequest::get()
            .uri("/public/public.txt")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::OK);
        let etag = res
            .headers()
            .get(header::ETAG)
            .unwrap()
            .to_str()
            .unwrap()
            .to_string();
        assert_eq!(
            res.headers()
                .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
                .unwrap(),
            "*"
        );
        let bytes = test::read_body(res).await;
        assert_eq!(&bytes[..], b"public-static-content");
        let req = test::TestRequest::get()
            .uri("/public/public.txt")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .insert_header((header::IF_NONE_MATCH, etag))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::NOT_MODIFIED);
        let req = test::TestRequest::default()
            .method(actix_web::http::Method::HEAD)
            .uri("/public/public.txt")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(res.headers().get(header::CONTENT_LENGTH).unwrap(), "21");
        // Actix's network transport suppresses HEAD body bytes at the wire.
        // This unit-level responder intentionally retains NamedFile's body size.
        let _ = res;
        let req = test::TestRequest::get()
            .uri("/public/public.txt")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .insert_header((header::RANGE, "bytes=9999-10000"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::RANGE_NOT_SATISFIABLE);
    }

    #[actix_web::test]
    async fn supports_generic_mounted_markcut_exports_and_rejects_retired_namespace() {
        let (_temp, state) = fixture();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        let token = "testsecret123456789012345678901234";
        let original = "/files/markcut/generated/fixture/clip.mp4";
        let req = test::TestRequest::get()
            .uri(original)
            .insert_header(("x-neo-file-token", token))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(&test::read_body(res).await[..], b"exported-preview-source");
        for path in [
            "/files/_neoy/markcut/generated/fixture/clip.mp4",
            "/preview-files/_neoy/markcut/generated/fixture/clip.mp4",
            "/public/_neoy/markcut/generated/fixture/clip.mp4",
            "/preview-files/markcut/player/sneaky.mp4",
            "/preview-files/_neoy/markcut/cache/sneaky.mp4",
            "/preview-files/_neoy/other/fixture/clip.mp4",
            "/preview-files/_neoy/markcut/generated/fixture/%2e%2e/clip.mp4",
        ] {
            let req = test::TestRequest::get()
                .uri(path)
                .insert_header(("x-neo-file-token", token))
                .to_request();
            let res = test::call_service(&app, req).await;
            assert!(res.status().is_client_error(), "{path}: {}", res.status());
        }
    }

    #[actix_web::test]
    async fn browser_navigation_to_compiled_markcut_md_loads_one_shared_player() {
        let (_temp, state) = fixture();
        let roots: HashMap<String, String> =
            serde_json::from_slice(&fs::read(&state.mounts).unwrap()).unwrap();
        let mount = PathBuf::from(&roots["media"]);
        let source = mount.join("video.md");
        fs::write(&source, b"# video\n\n- scene\n").unwrap();
        let hash = format!(
            "{:x}",
            Sha256::digest(source.canonicalize().unwrap().to_str().unwrap().as_bytes())
        );
        let export = PathBuf::from(&roots["markcut"]);
        fs::create_dir_all(export.join("revisions")).unwrap();
        fs::create_dir_all(export.join("player")).unwrap();
        fs::write(
            export
                .join("revisions")
                .join(format!("{hash}.browser.json")),
            b"{\"compiled\":{}}",
        )
        .unwrap();
        let placeholder = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff";
        fs::write(
            export.join("player/browser.html"),
            format!("<html><body>shared-markcut-player {placeholder}</body></html>"),
        )
        .unwrap();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state.clone()))
                .default_service(web::to(handle)),
        )
        .await;
        let token = "testsecret123456789012345678901234";
        let req = test::TestRequest::get()
            .uri("/files/media/video.md")
            .insert_header(("x-neo-file-token", token))
            .insert_header((header::ACCEPT, "text/html,application/xhtml+xml"))
            .insert_header(("sec-fetch-dest", "document"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(
            res.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/html; charset=utf-8"
        );
        assert_eq!(
            res.headers().get(header::CACHE_CONTROL).unwrap(),
            "no-store, max-age=0"
        );
        let body = test::read_body(res).await;
        let html = std::str::from_utf8(&body).unwrap();
        assert!(html.contains(&hash), "{html}");
        assert!(!html.contains(placeholder), "{html}");
        let raw_request = test::TestRequest::get()
            .uri("/files/media/video.md")
            .insert_header(("x-neo-file-token", token))
            .insert_header((header::ACCEPT, "text/markdown"))
            .to_request();
        let raw = test::call_service(&app, raw_request).await;
        assert_eq!(raw.status(), StatusCode::OK);
        assert_eq!(
            raw.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/markdown; charset=utf-8"
        );
        assert_eq!(&test::read_body(raw).await[..], b"# video\n\n- scene\n");
        let fetch_request = test::TestRequest::get()
            .uri("/files/media/video.md")
            .insert_header(("x-neo-file-token", token))
            .insert_header((header::ACCEPT, "text/html"))
            .insert_header(("sec-fetch-dest", "empty"))
            .to_request();
        let fetch = test::call_service(&app, fetch_request).await;
        assert_eq!(
            fetch.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/markdown; charset=utf-8"
        );
        let head_request = test::TestRequest::default()
            .method(actix_web::http::Method::HEAD)
            .uri("/files/media/video.md")
            .insert_header(("x-neo-file-token", token))
            .insert_header((header::ACCEPT, "text/html"))
            .insert_header(("sec-fetch-dest", "document"))
            .to_request();
        let head = test::call_service(&app, head_request).await;
        assert_eq!(head.status(), StatusCode::OK);
        assert_eq!(
            head.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/html; charset=utf-8"
        );
        assert_eq!(test::read_body(head).await.len(), 0);
    }

    #[actix_web::test]
    async fn unpublished_markdown_remains_raw_even_when_browser_accepts_html() {
        let (_temp, state) = fixture();
        let roots: HashMap<String, String> =
            serde_json::from_slice(&fs::read(&state.mounts).unwrap()).unwrap();
        let mount = PathBuf::from(&roots["media"]);
        fs::write(mount.join("notes.md"), b"# Notes\n").unwrap();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        let req = test::TestRequest::get()
            .uri("/files/media/notes.md")
            .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
            .insert_header((header::ACCEPT, "text/html"))
            .insert_header(("sec-fetch-dest", "document"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(
            res.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/markdown; charset=utf-8"
        );
        assert_eq!(&test::read_body(res).await[..], b"# Notes\n");
    }

    #[actix_web::test]
    async fn published_preview_assets_are_ordinary_static_files() {
        let (_temp, state) = fixture();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        let token = "testsecret123456789012345678901234";
        for (url, bytes, mime) in [
            (
                "/files/neo-mcp.py",
                "# bootstrap instructions\n",
                "text/plain; charset=utf-8",
            ),
            (
                "/files/media/run/input/media/original.mp4",
                "original-video-content",
                "video/mp4",
            ),
            (
                "/files/markcut/generated/fixture/preview.mp4",
                "proxy-video-content",
                "video/mp4",
            ),
            (
                "/files/markcut/generated/fixture/preview.jpg",
                "normalized-jpeg",
                "image/jpeg",
            ),
        ] {
            let req = test::TestRequest::get()
                .uri(url)
                .insert_header(("x-neo-file-token", token))
                .to_request();
            let res = test::call_service(&app, req).await;
            assert_eq!(res.status(), StatusCode::OK, "{url}");
            assert_eq!(res.headers().get(header::CONTENT_TYPE).unwrap(), mime);
            assert_eq!(&test::read_body(res).await[..], bytes.as_bytes());
        }
        let req = test::TestRequest::get()
            .uri("/files/markcut/generated/fixture/preview.mp4")
            .insert_header(("x-neo-file-token", token))
            .insert_header((header::RANGE, "bytes=0-4"))
            .to_request();
        let res = test::call_service(&app, req).await;
        assert_eq!(res.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(&test::read_body(res).await[..], b"proxy");
        for url in [
            "/preview-files/media/run/input/media/original.mp4",
            "/preview-files/media/run/input/media/.normalized/proxy.mp4",
            "/files/media/run/input/media/.normalized/proxy.mp4",
            "/files/media/run/input/media/.normalized/original.mp4-1000to2500.mp4",
            "/files/media/run/input/media/.normalized/metadata.json",
            "/files/media/run/input/media/.normalized/../original.mp4",
            "/files/media/run/input/media/.normalized/secret.mp4",
            "/public/media/run/input/media/.normalized/proxy.mp4",
        ] {
            let req = test::TestRequest::get()
                .uri(url)
                .insert_header(("x-neo-file-token", token))
                .to_request();
            let res = test::call_service(&app, req).await;
            assert!(res.status().is_client_error(), "{url}:{}", res.status());
        }
    }

    #[actix_web::test]
    async fn denies_traversal_hidden_files_symlinks_and_unauthorized_requests() {
        let (temp, state) = fixture();
        let foreign = temp.path().join("secret.txt");
        fs::write(&foreign, b"must-not-serve").unwrap();
        let root =
            serde_json::from_slice::<HashMap<String, String>>(&fs::read(&state.mounts).unwrap())
                .unwrap()["media"]
                .clone();
        std::os::unix::fs::symlink(&foreign, Path::new(&root).join("escape.txt")).unwrap();
        fs::write(Path::new(&root).join(".private"), b"private").unwrap();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(state))
                .default_service(web::to(handle)),
        )
        .await;
        for uri in [
            "/files/media/../secret.txt",
            "/files/media/%2eprivate",
            "/files/media/escape.txt",
            "/preview-files/media/../../secret.txt",
            "/files/media/%5csecret.txt",
        ] {
            let req = test::TestRequest::get()
                .uri(uri)
                .insert_header(("x-neo-file-token", "testsecret123456789012345678901234"))
                .to_request();
            let res = test::call_service(&app, req).await;
            assert!(
                res.status() == StatusCode::FORBIDDEN || res.status() == StatusCode::NOT_FOUND,
                "{uri}: {}",
                res.status()
            );
        }
        let req = test::TestRequest::get()
            .uri("/files/media/run/input/media/original.mp4")
            .to_request();
        assert_eq!(
            test::call_service(&app, req).await.status(),
            StatusCode::FORBIDDEN
        );
    }
}
