use crate::error::{ToolError, ToolResult};
use crate::handlers::{base64_encode, Handlers};
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::io::Read;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

const MAX_CONTENT_BYTES: usize = 5 * 1024 * 1024;

pub fn read(handlers: &Handlers, arguments: &Value) -> ToolResult {
    handlers.require_unlocked()?;
    let args = arguments
        .as_object()
        .ok_or_else(|| ToolError::new("content arguments must be an object"))?;
    let path = args
        .get("path")
        .and_then(Value::as_str)
        .filter(|value| !value.trim().is_empty() && value.len() <= 4096)
        .ok_or_else(|| ToolError::new("path must be a non-empty local file path"))?;
    if path.contains("://") {
        return Err(ToolError::new("content reads local files, not URLs"));
    }
    let mime = args
        .get("mimeType")
        .and_then(Value::as_str)
        .ok_or_else(|| ToolError::new("mimeType is required"))?;
    let kind = match mime {
        "image/png" | "image/jpeg" | "image/gif" | "image/webp" => "image",
        "audio/wav" | "audio/mpeg" => "audio",
        "text/plain" => "text",
        _ => return Err(ToolError::new("Unsupported content MIME type")),
    };

    let path = handlers.context.resolve_path(path);
    let metadata =
        fs::metadata(&path).map_err(|_| ToolError::new("Local content file is not accessible"))?;
    if !metadata.is_file() {
        return Err(ToolError::new("Content must be a regular file"));
    }
    let max = handlers.context.max_output_bytes.min(MAX_CONTENT_BYTES);
    if metadata.len() > max as u64 {
        return Err(ToolError::new("Content exceeds the byte limit"));
    }
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY)
        .open(path)
        .map_err(|_| ToolError::new("Local content file could not be opened"))?;
    let opened = file
        .metadata()
        .map_err(|_| ToolError::new("Local content file could not be verified"))?;
    if !opened.is_file() || opened.dev() != metadata.dev() || opened.ino() != metadata.ino() {
        return Err(ToolError::new("Content file changed while opening"));
    }
    if opened.len() > max as u64 {
        return Err(ToolError::new("Content exceeds the byte limit"));
    }
    let mut bytes = Vec::with_capacity(opened.len() as usize);
    file.take((max + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| ToolError::new("Local content file could not be read"))?;
    if bytes.len() > max {
        return Err(ToolError::new("Content exceeds the byte limit"));
    }
    if kind == "text" {
        let text = std::str::from_utf8(&bytes)
            .ok()
            .filter(|text| !text.contains('\0'))
            .ok_or_else(|| ToolError::new("File data does not match text/plain UTF-8"))?;
        return Ok(json!({"type":"text","text":text}));
    }
    if !has_signature(mime, &bytes) {
        return Err(ToolError::new(
            "File signature does not match the requested MIME type",
        ));
    }
    Ok(json!({"type":kind,"mimeType":mime,"data":base64_encode(&bytes)}))
}

fn has_signature(mime: &str, bytes: &[u8]) -> bool {
    match mime {
        "image/png" => {
            bytes.starts_with(b"\x89PNG\r\n\x1a\n") && bytes.get(12..16) == Some(b"IHDR")
        }
        "image/jpeg" => bytes.starts_with(b"\xff\xd8\xff"),
        "image/gif" => bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a"),
        "image/webp" => riff(bytes, b"WEBP"),
        "audio/wav" => riff(bytes, b"WAVE"),
        "audio/mpeg" => mp3(bytes),
        _ => false,
    }
}

fn riff(bytes: &[u8], variant: &[u8; 4]) -> bool {
    let Some(size) = bytes.get(4..8).and_then(|value| value.try_into().ok()) else {
        return false;
    };
    let declared = u32::from_le_bytes(size) as usize;
    bytes.starts_with(b"RIFF")
        && bytes.get(8..12) == Some(variant)
        && declared.checked_add(8) == Some(bytes.len())
}

fn mp3(bytes: &[u8]) -> bool {
    // Skip an optional ID3v2 tag, then require a plausible Layer III frame.
    let offset = if bytes.starts_with(b"ID3") {
        let Some(header) = bytes.get(..10) else {
            return false;
        };
        if !(2..=4).contains(&header[3])
            || header[4] == 255
            || header[6..10].iter().any(|b| b & 128 != 0)
        {
            return false;
        }
        let size = header[6..10]
            .iter()
            .fold(0usize, |n, b| (n << 7) | *b as usize);
        10 + size
            + if header[3] == 4 && header[5] & 16 != 0 {
                10
            } else {
                0
            }
    } else {
        0
    };
    let Some(h) = bytes.get(offset..offset + 4) else {
        return false;
    };
    let version = (h[1] >> 3) & 3;
    let bitrate = (h[2] >> 4) as usize;
    let sample = ((h[2] >> 2) & 3) as usize;
    if h[0] != 255
        || h[1] & 224 != 224
        || version == 1
        || h[1] & 6 != 2
        || bitrate == 0
        || bitrate == 15
        || sample == 3
    {
        return false;
    }
    let rates = if version == 3 {
        [
            0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320,
        ]
    } else {
        [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    };
    let hz = [44100, 48000, 32000][sample]
        / if version == 3 {
            1
        } else if version == 2 {
            2
        } else {
            4
        };
    let frame = (if version == 3 { 144000 } else { 72000 }) * rates[bitrate] / hz
        + ((h[2] >> 1) & 1) as usize;
    bytes.len() >= offset + frame
}
