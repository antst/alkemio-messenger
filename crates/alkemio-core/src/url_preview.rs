use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use alkemio_domain::{
    MediaVariant, UrlPreview, extract_html_url_preview, is_public_unicast_ip,
    sanitize_external_preview_url,
};
use alkemio_store::LocalStore;
use reqwest::header::{ACCEPT, CONTENT_TYPE, LOCATION};
use url::{Host, Url};

const MAX_REDIRECTS: usize = 3;
const MAX_HTML_BYTES: usize = 128 * 1024;
const MAX_IMAGE_BYTES: usize = 2 * 1024 * 1024;
const DNS_TIMEOUT: Duration = Duration::from_secs(3);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(8);

pub const POSITIVE_CACHE_TTL_MS: i64 = 24 * 60 * 60 * 1000;
pub const NEGATIVE_CACHE_TTL_MS: i64 = 10 * 60 * 1000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PreviewFetchOutcome {
    Preview(UrlPreview),
    /// Non-HTML, blocked/unsafe URL, 4xx, redirect limit, or HTML lacking title/description.
    /// Safe to negative-cache briefly so scrolling does not re-fetch repeatedly.
    EmptyCacheable,
    /// Network timeout, DNS outage, or 5xx — do NOT negative-cache.
    TransientFailure,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct PreviewFetchPolicy {
    #[cfg(test)]
    allow_loopback: bool,
}

impl PreviewFetchPolicy {
    pub(crate) const fn strict() -> Self {
        Self {
            #[cfg(test)]
            allow_loopback: false,
        }
    }

    #[cfg(test)]
    pub(crate) const fn test_loopback() -> Self {
        Self {
            allow_loopback: true,
        }
    }

    fn is_allowed_ip(self, ip: IpAddr) -> bool {
        #[cfg(test)]
        if self.allow_loopback && ip.is_loopback() {
            return true;
        }
        is_public_unicast_ip(ip)
    }

    pub(crate) fn sanitize_url(self, raw: &str) -> Option<Url> {
        #[cfg(test)]
        if self.allow_loopback {
            let trimmed = raw.trim();
            if trimmed.is_empty() || trimmed.len() > 2048 {
                return None;
            }
            let mut parsed = Url::parse(trimmed).ok()?;
            if !matches!(parsed.scheme(), "http" | "https") {
                return None;
            }
            if !parsed.username().is_empty() || parsed.password().is_some() {
                return None;
            }
            match parsed.host()? {
                Host::Ipv4(v4) if v4.is_loopback() => {
                    parsed.set_fragment(None);
                    return Some(parsed);
                }
                Host::Ipv6(v6) if v6.is_loopback() => {
                    parsed.set_fragment(None);
                    return Some(parsed);
                }
                _ => {}
            }
        }
        sanitize_external_preview_url(raw)
    }
}

#[cfg(test)]
pub(crate) async fn fetch_url_preview_strict(
    raw_url: &str,
    store: &LocalStore,
) -> PreviewFetchOutcome {
    fetch_url_preview_with_policy(raw_url, store, PreviewFetchPolicy::strict()).await
}

pub(crate) async fn fetch_url_preview_with_policy(
    raw_url: &str,
    store: &LocalStore,
    policy: PreviewFetchPolicy,
) -> PreviewFetchOutcome {
    let Some(requested_url) = policy.sanitize_url(raw_url) else {
        return PreviewFetchOutcome::EmptyCacheable;
    };
    let requested_normalized = requested_url.to_string();

    let (final_url, html_bytes) = match fetch_pinned_bytes(
        &requested_normalized,
        policy,
        "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1",
        is_html_content_type,
        MAX_HTML_BYTES,
    )
    .await
    {
        PinnedFetchOutcome::Ok { final_url, bytes } => (final_url, bytes),
        PinnedFetchOutcome::EmptyCacheable => return PreviewFetchOutcome::EmptyCacheable,
        PinnedFetchOutcome::TransientFailure => return PreviewFetchOutcome::TransientFailure,
    };

    let html = String::from_utf8_lossy(&html_bytes);
    let Some(mut preview) =
        extract_html_url_preview(&requested_normalized, &final_url, &html, now_ms())
    else {
        return PreviewFetchOutcome::EmptyCacheable;
    };

    // Download & cache any `og:image` / `twitter:image` thumbnail through the SAME DNS-pinned,
    // redirect-checked, SSRF-safe path into `media_cache` so native UI shells only ever read a
    // verified local file handle (`image_local_path`) and never resolve/fetch external image URLs.
    if let Some(ref img_url) = preview.image_url {
        preview.image_local_path = fetch_and_cache_pinned_thumbnail(img_url, store, policy)
            .await
            .map(|p| p.to_string_lossy().to_string());
    }

    PreviewFetchOutcome::Preview(preview)
}

pub(crate) async fn fetch_and_cache_pinned_thumbnail(
    img_url: &str,
    store: &LocalStore,
    policy: PreviewFetchPolicy,
) -> Option<PathBuf> {
    let normalized = policy.sanitize_url(img_url)?.to_string();
    let cache_key = format!("url-preview-img:{normalized}");
    if let Ok(Some(cached)) = store.get_cached_media(&cache_key, MediaVariant::Original) {
        return Some(cached);
    }
    match fetch_pinned_bytes(
        &normalized,
        policy,
        "image/png,image/jpeg,image/webp,image/gif,image/avif;q=0.9,*/*;q=0.1",
        is_safe_raster_image_content_type,
        MAX_IMAGE_BYTES,
    )
    .await
    {
        PinnedFetchOutcome::Ok { bytes, .. } if !bytes.is_empty() => store
            .put_cached_media(&cache_key, MediaVariant::Original, &bytes)
            .ok(),
        _ => None,
    }
}

enum PinnedFetchOutcome {
    Ok { final_url: String, bytes: Vec<u8> },
    EmptyCacheable,
    TransientFailure,
}

async fn fetch_pinned_bytes(
    raw_url: &str,
    policy: PreviewFetchPolicy,
    accept_header: &str,
    content_type_ok: fn(&str) -> bool,
    max_bytes: usize,
) -> PinnedFetchOutcome {
    let Some(mut current_url) = policy.sanitize_url(raw_url) else {
        return PinnedFetchOutcome::EmptyCacheable;
    };

    for hop in 0..=MAX_REDIRECTS {
        let Some(host_str) = current_url.host_str().map(str::to_string) else {
            return PinnedFetchOutcome::EmptyCacheable;
        };
        let Some(port) = current_url.port_or_known_default() else {
            return PinnedFetchOutcome::EmptyCacheable;
        };

        let resolved = match resolve_and_validate_host(&host_str, port, policy).await {
            ResolveOutcome::Allowed(addr) => addr,
            ResolveOutcome::Blocked => return PinnedFetchOutcome::EmptyCacheable,
            ResolveOutcome::DnsError => return PinnedFetchOutcome::TransientFailure,
        };

        let mut builder = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .no_proxy()
            .connect_timeout(CONNECT_TIMEOUT)
            .timeout(REQUEST_TIMEOUT)
            .user_agent("AlkemioMessenger/1.0 (+https://alkem.io)");

        if matches!(current_url.host(), Some(Host::Domain(_))) {
            builder = builder.resolve(&host_str, resolved);
        }

        let Ok(client) = builder.build() else {
            return PinnedFetchOutcome::TransientFailure;
        };

        let resp = match client
            .get(current_url.as_str())
            .header(ACCEPT, accept_header)
            .send()
            .await
        {
            Ok(r) => r,
            Err(_) => return PinnedFetchOutcome::TransientFailure,
        };

        let status = resp.status();
        if matches!(status.as_u16(), 301 | 302 | 303 | 307 | 308) {
            if hop == MAX_REDIRECTS {
                return PinnedFetchOutcome::EmptyCacheable;
            }
            let Some(loc) = resp.headers().get(LOCATION).and_then(|v| v.to_str().ok()) else {
                return PinnedFetchOutcome::EmptyCacheable;
            };
            let Ok(joined) = current_url.join(loc.trim()) else {
                return PinnedFetchOutcome::EmptyCacheable;
            };
            let Some(next_safe) = policy.sanitize_url(joined.as_str()) else {
                return PinnedFetchOutcome::EmptyCacheable;
            };
            current_url = next_safe;
            continue;
        }

        if status.is_server_error() || status.as_u16() == 429 {
            return PinnedFetchOutcome::TransientFailure;
        }
        if !status.is_success() {
            return PinnedFetchOutcome::EmptyCacheable;
        }

        let ct_valid = resp
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|ct| {
                let media_type = ct.split(';').next().unwrap_or("").trim();
                content_type_ok(media_type)
            })
            .unwrap_or(false);
        if !ct_valid {
            return PinnedFetchOutcome::EmptyCacheable;
        }

        // Read bounded bytes cleanly without stopping early on raw substrings like `</head>`
        // that may appear inside `<script>` strings or HTML comments.
        let bytes = match read_bounded_bytes(resp, max_bytes).await {
            Ok(b) => b,
            Err(_) => return PinnedFetchOutcome::TransientFailure,
        };
        return PinnedFetchOutcome::Ok {
            final_url: current_url.to_string(),
            bytes,
        };
    }

    PinnedFetchOutcome::EmptyCacheable
}

fn is_html_content_type(media_type: &str) -> bool {
    media_type.eq_ignore_ascii_case("text/html")
        || media_type.eq_ignore_ascii_case("application/xhtml+xml")
}

/// Strictly allows safe raster image formats only (explicitly excludes `image/svg+xml`).
fn is_safe_raster_image_content_type(media_type: &str) -> bool {
    media_type.eq_ignore_ascii_case("image/png")
        || media_type.eq_ignore_ascii_case("image/jpeg")
        || media_type.eq_ignore_ascii_case("image/jpg")
        || media_type.eq_ignore_ascii_case("image/webp")
        || media_type.eq_ignore_ascii_case("image/gif")
        || media_type.eq_ignore_ascii_case("image/avif")
}

enum ResolveOutcome {
    Allowed(SocketAddr),
    Blocked,
    DnsError,
}

async fn resolve_and_validate_host(
    host: &str,
    port: u16,
    policy: PreviewFetchPolicy,
) -> ResolveOutcome {
    if let Ok(ip) = host.trim_matches(['[', ']']).parse::<IpAddr>() {
        return if policy.is_allowed_ip(ip) {
            ResolveOutcome::Allowed(SocketAddr::new(ip, port))
        } else {
            ResolveOutcome::Blocked
        };
    }

    let lookup = tokio::time::timeout(DNS_TIMEOUT, tokio::net::lookup_host((host, port))).await;
    let Ok(Ok(iter)) = lookup else {
        return ResolveOutcome::DnsError;
    };
    let addrs: Vec<SocketAddr> = iter.collect();
    if addrs.is_empty() {
        return ResolveOutcome::DnsError;
    }
    // Fail-closed: EVERY resolved IP must be allowed (prevents split-horizon / dual-homed SSRF).
    if !addrs.iter().all(|addr| policy.is_allowed_ip(addr.ip())) {
        return ResolveOutcome::Blocked;
    }
    ResolveOutcome::Allowed(addrs[0])
}

async fn read_bounded_bytes(
    mut resp: reqwest::Response,
    max_bytes: usize,
) -> Result<Vec<u8>, reqwest::Error> {
    let mut buf = Vec::with_capacity(max_bytes.min(16 * 1024));
    while buf.len() < max_bytes {
        let Some(chunk) = resp.chunk().await? else {
            break;
        };
        let remaining = max_bytes - buf.len();
        let take = chunk.len().min(remaining);
        buf.extend_from_slice(&chunk[..take]);
    }
    Ok(buf)
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    async fn spawn_http_once(responses: Vec<&'static [u8]>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            for raw_resp in responses {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let mut req_buf = [0u8; 4096];
                let _ = stream.read(&mut req_buf).await;
                let _ = stream.write_all(raw_resp).await;
                let _ = stream.shutdown().await;
            }
        });
        format!("http://127.0.0.1:{}", addr.port())
    }

    #[tokio::test]
    async fn strict_policy_blocks_loopback_private_metadata_iana_ipv6_and_credentials() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();
        for blocked in [
            "http://127.0.0.1:8080/secret",
            "http://localhost/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/internal",
            "http://[::1]:8080/",
            "https://[2001:2::1]/bench",
            "https://[3fff::1]/doc",
            "http://user:pass@alkem.io/",
            "file:///etc/passwd",
            "ftp://example.com/file",
        ] {
            assert_eq!(
                fetch_url_preview_strict(blocked, &store).await,
                PreviewFetchOutcome::EmptyCacheable,
                "strict SSRF policy must block {blocked}"
            );
        }
    }

    #[tokio::test]
    async fn follows_bounded_redirects_reads_past_script_head_tag_and_caches_pinned_thumbnails() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let base = spawn_http_once(vec![
            b"HTTP/1.1 302 Found\r\nLocation: /article\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n\
             <html><head>\
             <script>const decoy = \"</head>\";</script>\
             <meta property=\"og:site_name\" content=\"Alkemio\" />\
             <meta property=\"og:title\" content=\"WP-M2e Preview\" />\
             <meta property=\"og:description\" content=\"SSRF-safe unfurling\" />\
             </head><body>ok</body></html>",
        ])
        .await;

        let outcome = fetch_url_preview_with_policy(
            &format!("{base}/short"),
            &store,
            PreviewFetchPolicy::test_loopback(),
        )
        .await;
        match outcome {
            PreviewFetchOutcome::Preview(p) => {
                assert_eq!(p.title.as_deref(), Some("WP-M2e Preview"));
                assert_eq!(p.description.as_deref(), Some("SSRF-safe unfurling"));
                assert_eq!(p.site_name.as_deref(), Some("Alkemio"));
                assert_eq!(p.canonical_url, format!("{base}/article"));
            }
            other => panic!("expected Preview, got {other:?}"),
        }

        // Pinned thumbnail download caches raster PNG locally, while rejecting SVG & SSRF redirect!
        let png_srv = spawn_http_once(vec![
            b"HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nConnection: close\r\n\r\n\x89PNG\r\n\x1a\nFAKE",
        ])
        .await;
        let cached_path = fetch_and_cache_pinned_thumbnail(
            &format!("{png_srv}/card.png"),
            &store,
            PreviewFetchPolicy::test_loopback(),
        )
        .await
        .expect("expected pinned PNG thumbnail cached on disk");
        assert!(cached_path.is_file());

        let svg_srv = spawn_http_once(vec![
            b"HTTP/1.1 200 OK\r\nContent-Type: image/svg+xml\r\nConnection: close\r\n\r\n<svg/>",
        ])
        .await;
        assert!(
            fetch_and_cache_pinned_thumbnail(
                &format!("{svg_srv}/bad.svg"),
                &store,
                PreviewFetchPolicy::test_loopback(),
            )
            .await
            .is_none(),
            "SVG thumbnails must be rejected"
        );

        let img_ssrf_redirect = spawn_http_once(vec![
            b"HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/latest/meta-data/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        ])
        .await;
        assert!(
            fetch_and_cache_pinned_thumbnail(
                &format!("{img_ssrf_redirect}/redirect.png"),
                &store,
                PreviewFetchPolicy::test_loopback(),
            )
            .await
            .is_none(),
            "thumbnail redirect to metadata IP must be blocked"
        );

        // Non-HTML page content type returns EmptyCacheable without failing.
        let non_html = spawn_http_once(vec![
            b"HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nConnection: close\r\n\r\n%PDF-1.7",
        ])
        .await;
        assert_eq!(
            fetch_url_preview_with_policy(&non_html, &store, PreviewFetchPolicy::test_loopback())
                .await,
            PreviewFetchOutcome::EmptyCacheable
        );

        // Redirect to cloud metadata IP is strictly blocked even under test_loopback!
        let ssrf_redirect = spawn_http_once(vec![
            b"HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/latest/meta-data/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        ])
        .await;
        assert_eq!(
            fetch_url_preview_with_policy(
                &ssrf_redirect,
                &store,
                PreviewFetchPolicy::test_loopback()
            )
            .await,
            PreviewFetchOutcome::EmptyCacheable
        );
    }
}
