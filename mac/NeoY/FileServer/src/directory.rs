//! Opt-in indexes for existing public mounts. Listing uses confined descriptors
//! and never inherits the static export root or follows symlink directories.
use actix_web::{http::header, web, HttpRequest, HttpResponse};
use cap_std::fs::Dir;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use std::{
    collections::HashMap,
    fs,
    io::{self, Read},
    path::{Path, PathBuf},
};

const MAX_CONFIG_BYTES: usize = 64 * 1024;
const MAX_SCAN_ENTRIES: usize = 4096;
const MAX_SHOWN_ENTRIES: usize = 500;

fn enabled(config: &Path, name: &str, root: &Path) -> bool {
    let Some(file) = fs::File::open(config.with_file_name("file-browse.json")).ok() else {
        return false;
    };
    let mut bytes = Vec::new();
    if file
        .take(MAX_CONFIG_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .is_err()
        || bytes.len() > MAX_CONFIG_BYTES
    {
        return false;
    }
    serde_json::from_slice::<HashMap<String, PathBuf>>(&bytes)
        .ok()
        .is_some_and(|mounts| mounts.get(name).is_some_and(|bound| bound == root))
}

#[cfg(unix)]
fn open_root(root: &Path) -> io::Result<Dir> {
    use std::os::unix::fs::OpenOptionsExt;
    fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(root)
        .map(Dir::from_std_file)
}

#[cfg(not(unix))]
fn open_root(_: &Path) -> io::Result<Dir> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "unsupported directory transport",
    ))
}

#[cfg(unix)]
fn open_child(dir: &Dir, name: &str) -> io::Result<Dir> {
    use std::ffi::CString;
    use std::os::fd::{AsRawFd, FromRawFd};
    let name = CString::new(name)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid directory name"))?;
    // One validated component at a time. openat is relative to the held
    // parent, and O_NOFOLLOW rejects a symlink even if an entry is replaced.
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // A successful openat returns a new, exclusively owned descriptor.
    let file = unsafe { fs::File::from_raw_fd(fd) };
    Ok(Dir::from_std_file(file))
}

#[cfg(not(unix))]
fn open_child(_: &Dir, _: &str) -> io::Result<Dir> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "unsupported directory transport",
    ))
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#39;")
}

fn encoded(name: &str) -> String {
    utf8_percent_encode(name, NON_ALPHANUMERIC).to_string()
}

fn listing(config: &Path, root: &Path, mount: &str, path: &[String]) -> Option<String> {
    if !enabled(config, mount, root) || !path.iter().all(|part| valid_entry(part)) {
        return None;
    }
    let mut dir = open_root(root).ok()?;
    for part in path {
        dir = open_child(&dir, part).ok()?;
    }
    let mut items = Vec::new();
    let mut limited = false;
    for (i, entry) in dir.entries().ok()?.enumerate() {
        if i >= MAX_SCAN_ENTRIES {
            limited = true;
            break;
        }
        let Ok(entry) = entry else { continue };
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if !valid_entry(&name) {
            continue;
        }
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_file() || kind.is_dir() {
            items.push((!kind.is_dir(), name));
        }
    }
    items.sort_unstable();
    if items.len() > MAX_SHOWN_ENTRIES {
        limited = true;
        items.truncate(MAX_SHOWN_ENTRIES);
    }
    let mut base = format!("/files/{}/", encoded(mount));
    let mut breadcrumbs = format!("<a href=\"{base}\">{}</a>", escape(mount));
    for part in path {
        base.push_str(&encoded(part));
        base.push('/');
        breadcrumbs.push_str(&format!(" / <a href=\"{base}\">{}</a>", escape(part)));
    }
    let mut html = String::from(
        "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>Neo Files</title><style>body{max-width:52rem;margin:2rem auto;padding:0 1rem;font:16px system-ui}a{color:#0645ad;overflow-wrap:anywhere}li{padding:.4rem 0}</style><main><h1>Neo Files</h1>",
    );
    html.push_str(&format!(
        "<nav aria-label=\"Folder\">{breadcrumbs}</nav><ul>"
    ));
    for (is_file, name) in items {
        let suffix = if is_file { "" } else { "/" };
        html.push_str(&format!(
            "<li><a href=\"{base}{}{suffix}\">{}{suffix}</a></li>",
            encoded(&name),
            escape(&name)
        ));
    }
    html.push_str("</ul>");
    if limited {
        html.push_str("<p>This folder is large. The listing is limited.</p>");
    }
    html.push_str("</main></html>");
    Some(html)
}

fn valid_entry(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('.')
        && !name.contains(['/', '\\'])
        && !name.chars().any(char::is_control)
}

pub async fn response(
    req: &HttpRequest,
    config: PathBuf,
    root: PathBuf,
    mount: String,
    path: Vec<String>,
) -> HttpResponse {
    let Ok(Some(html)) = web::block(move || listing(&config, &root, &mount, &path)).await else {
        return crate::denied(actix_web::http::StatusCode::NOT_FOUND);
    };
    let mut response = HttpResponse::Ok();
    response
        .insert_header((header::CONTENT_TYPE, "text/html; charset=utf-8"))
        .insert_header((header::CACHE_CONTROL, "private, no-store"))
        .insert_header((header::CONTENT_SECURITY_POLICY, "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"))
        .insert_header(("X-Content-Type-Options", "nosniff"))
        .insert_header(("Referrer-Policy", "no-referrer"))
        .insert_header(("X-Robots-Tag", "noindex, nofollow"));
    if req.method() == actix_web::http::Method::HEAD {
        response
            .insert_header((header::CONTENT_LENGTH, html.len()))
            .finish()
    } else {
        response.body(html)
    }
}
