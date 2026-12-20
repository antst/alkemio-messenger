use crate::MediaKind;

/// Infers a canonical MIME type from a filename's extension (§7.6 shared media classifier).
pub fn infer_mime_type_from_filename(filename: &str) -> &'static str {
    let trimmed = filename.trim().trim_end_matches(['.', ' ']);
    let ext = trimmed
        .rsplit_once('.')
        .map(|(_, e)| e.to_ascii_lowercase());
    match ext.as_deref() {
        Some("png") => "image/png",
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("heic" | "heif") => "image/heic",
        Some("avif") => "image/avif",
        Some("bmp") => "image/bmp",
        Some("tif" | "tiff") => "image/tiff",
        Some("svg") => "image/svg+xml",
        Some("mp4" | "m4v") => "video/mp4",
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        Some("mkv") => "video/x-matroska",
        Some("mp3") => "audio/mpeg",
        Some("m4a" | "aac") => "audio/mp4",
        Some("ogg" | "oga") => "audio/ogg",
        Some("opus") => "audio/opus",
        Some("wav") => "audio/wav",
        Some("flac") => "audio/flac",
        Some("pdf") => "application/pdf",
        Some("txt") => "text/plain",
        Some("md" | "markdown") => "text/markdown",
        Some("csv") => "text/csv",
        Some("json") => "application/json",
        Some("zip") => "application/zip",
        Some("docx") => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        Some("xlsx") => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        Some("pptx") => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream",
    }
}

/// Classifies a MIME type into a high-level `MediaKind` for consistent UI dispatch.
pub fn media_kind_for_mime(mime: &str) -> MediaKind {
    let lower = mime.trim().to_ascii_lowercase();
    if lower.starts_with("image/") {
        MediaKind::Image
    } else if lower.starts_with("video/") {
        MediaKind::Video
    } else if lower.starts_with("audio/") {
        MediaKind::Audio
    } else {
        MediaKind::File
    }
}

/// Formats a byte count into a concise human-readable label (`"512 B"`, `"340 KB"`, `"1.4 MB"`).
pub fn format_file_size_label(bytes: u64) -> String {
    const KB: f64 = 1024.0;
    const MB: f64 = 1024.0 * 1024.0;
    const GB: f64 = 1024.0 * 1024.0 * 1024.0;

    let b = bytes as f64;
    if bytes < 1024 {
        format!("{bytes} B")
    } else if b < MB {
        let kb = b / KB;
        if kb >= 100.0 {
            format!("{kb:.0} KB")
        } else {
            format!("{kb:.1} KB")
        }
    } else if b < GB {
        format!("{:.1} MB", b / MB)
    } else {
        format!("{:.2} GB", b / GB)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mime_inference_and_classification() {
        assert_eq!(infer_mime_type_from_filename("photo.PNG"), "image/png");
        assert_eq!(infer_mime_type_from_filename("clip.mov"), "video/quicktime");
        assert_eq!(infer_mime_type_from_filename("voice.ogg"), "audio/ogg");
        assert_eq!(infer_mime_type_from_filename("spec.pdf"), "application/pdf");
        assert_eq!(
            infer_mime_type_from_filename("archive.bin"),
            "application/octet-stream"
        );

        assert_eq!(media_kind_for_mime("image/webp"), MediaKind::Image);
        assert_eq!(media_kind_for_mime("video/mp4"), MediaKind::Video);
        assert_eq!(media_kind_for_mime("audio/opus"), MediaKind::Audio);
        assert_eq!(media_kind_for_mime("application/pdf"), MediaKind::File);
    }

    #[test]
    fn human_file_size_formatting() {
        assert_eq!(format_file_size_label(512), "512 B");
        assert_eq!(format_file_size_label(1536), "1.5 KB");
        assert_eq!(format_file_size_label(348_160), "340 KB");
        assert_eq!(format_file_size_label(2_621_440), "2.5 MB");
    }
}
