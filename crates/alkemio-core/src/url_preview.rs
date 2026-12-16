use std::net::{IpAddr, SocketAddr};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use alkemio_domain::{
    UrlPreview, extract_html_url_preview, is_public_unicast_ip, sanitize_external_preview_url,
};
use reqwest::header::{CONTENT_TYPE, LOCATION};
use url::{Host, Url};

const MAX_REDIRECTS: usize = 3;
const MAX_HTML_BYTES: usize = 128 * 1024;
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

pub(crate) async fn fetch_url_preview_strict(raw_url: &str) -> PreviewFetchOutcome {
    fetch_url_preview_with_policy(raw_url, PreviewFetchPolicy::strict()).await
}

pub(crate) async fn fetch_url_preview_with_policy(
    raw_url: &str,
    policy: PreviewFetchPolicy,
) -> PreviewFetchOutcome {
    let Some(mut current_url) = policy.sanitize_url(raw_url) else {
        return PreviewFetchOutcome::EmptyCacheable;
    };
    let requested_normalized = current_url.to_string();

    for hop in 0..=MAX_REDIRECTS {
        let Some(host_str) = current_url.host_str().map(str::to_string) else {
            return PreviewFetchOutcome::EmptyCacheable;
        };
        let Some(port) = current_url.port_or_known_default() else {
            return PreviewFetchOutcome::EmptyCacheable;
        };

        let resolved = match resolve_and_validate_host(&host_str, port, policy).await {
            ResolveOutcome::Allowed(addr) => addr,
            ResolveOutcome::Blocked => return PreviewFetchOutcome::EmptyCacheable,
            ResolveOutcome::DnsError => return PreviewFetchOutcome::TransientFailure,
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
            return PreviewFetchOutcome::TransientFailure;
        };

        let resp = match client
            .get(current_url.as_str())
            .header(
                reqwest::header::ACCEPT,
                "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1",
            )
            .send()
            .await
        {
            Ok(r) => r,
            Err(_) => return PreviewFetchOutcome::TransientFailure,
        };

        let status = resp.status();
        if matches!(status.as_u16(), 301 | 302 | 303 | 307 | 308) {
            if hop == MAX_REDIRECTS {
                return PreviewFetchOutcome::EmptyCacheable;
            }
            let Some(loc) = resp.headers().get(LOCATION).and_then(|v| v.to_str().ok()) else {
                return PreviewFetchOutcome::EmptyCacheable;
            };
            let Ok(joined) = current_url.join(loc.trim()) else {
                return PreviewFetchOutcome::EmptyCacheable;
            };
            let Some(next_safe) = policy.sanitize_url(joined.as_str()) else {
                return PreviewFetchOutcome::EmptyCacheable;
            };
            current_url = next_safe;
            continue;
        }

        if status.is_server_error() || status.as_u16() == 429 {
            return PreviewFetchOutcome::TransientFailure;
        }
        if !status.is_success() {
            return PreviewFetchOutcome::EmptyCacheable;
        }

        let is_html = resp
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|ct| {
                let media_type = ct.split(';').next().unwrap_or("").trim();
                media_type.eq_ignore_ascii_case("text/html")
                    || media_type.eq_ignore_ascii_case("application/xhtml+xml")
            })
            .unwrap_or(false);
        if !is_html {
            return PreviewFetchOutcome::EmptyCacheable;
        }

        let html_bytes = match read_bounded_html(resp).await {
            Ok(bytes) => bytes,
            Err(_) => return PreviewFetchOutcome::TransientFailure,
        };
        let html = String::from_utf8_lossy(&html_bytes);
        let final_url_str = current_url.to_string();
        let Some(mut preview) =
            extract_html_url_preview(&requested_normalized, &final_url_str, &html, now_ms())
        else {
            return PreviewFetchOutcome::EmptyCacheable;
        };

        // Defense-in-depth: validate `og:image` host DNS as well so the UI image loader can
        // never be steered toward a private/loopback/metadata IP via an external domain.
        if let Some(ref img_url_str) = preview.image_url {
            let keep_image = match policy.sanitize_url(img_url_str) {
                Some(img_url) => {
                    if img_url.host_str() == Some(host_str.as_str()) {
                        true
                    } else if let (Some(img_host), Some(img_port)) =
                        (img_url.host_str(), img_url.port_or_known_default())
                    {
                        matches!(
                            resolve_and_validate_host(img_host, img_port, policy).await,
                            ResolveOutcome::Allowed(_)
                        )
                    } else {
                        false
                    }
                }
                None => false,
            };
            if !keep_image {
                preview.image_url = None;
            }
        }

        return PreviewFetchOutcome::Preview(preview);
    }

    PreviewFetchOutcome::EmptyCacheable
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

async fn read_bounded_html(mut resp: reqwest::Response) -> Result<Vec<u8>, reqwest::Error> {
    let mut buf = Vec::with_capacity(16 * 1024);
    while buf.len() < MAX_HTML_BYTES {
        let Some(chunk) = resp.chunk().await? else {
            break;
        };
        let prev_len = buf.len();
        let remaining = MAX_HTML_BYTES - prev_len;
        let take = chunk.len().min(remaining);
        buf.extend_from_slice(&chunk[..take]);
        let scan_start = prev_len.saturating_sub(6);
        if contains_ascii_case_insensitive(&buf[scan_start..], b"</head>") {
            break;
        }
    }
    Ok(buf)
}

fn contains_ascii_case_insensitive(haystack: &[u8], needle_lower: &[u8]) -> bool {
    if needle_lower.is_empty() || needle_lower.len() > haystack.len() {
        return false;
    }
    haystack
        .windows(needle_lower.len())
        .any(|w| w.eq_ignore_ascii_case(needle_lower))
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

    async fn spawn_http_once(responses: Vec<&'static str>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            for raw_resp in responses {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let mut req_buf = [0u8; 4096];
                let _ = stream.read(&mut req_buf).await;
                let _ = stream.write_all(raw_resp.as_bytes()).await;
                let _ = stream.shutdown().await;
            }
        });
        format!("http://127.0.0.1:{}", addr.port())
    }

    #[tokio::test]
    async fn strict_policy_blocks_loopback_private_metadata_and_credentials() {
        for blocked in [
            "http://127.0.0.1:8080/secret",
            "http://localhost/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/internal",
            "http://[::1]:8080/",
            "http://user:pass@alkem.io/",
            "file:///etc/passwd",
            "ftp://example.com/file",
        ] {
            assert_eq!(
                fetch_url_preview_strict(blocked).await,
                PreviewFetchOutcome::EmptyCacheable,
                "strict SSRF policy must block {blocked}"
            );
        }
    }

    #[tokio::test]
    async fn follows_bounded_redirects_extracts_og_and_rejects_non_html_or_ssrf_redirect() {
        let base = spawn_http_once(vec![
            "HTTP/1.1 302 Found\r\nLocation: /article\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n\
             <html><head>\
             <meta property=\"og:site_name\" content=\"Alkemio\" />\
             <meta property=\"og:title\" content=\"WP-M2e Preview\" />\
             <meta property=\"og:description\" content=\"SSRF-safe unfurling\" />\
             </head><body>ok</body></html>",
        ])
        .await;

        let outcome = fetch_url_preview_with_policy(
            &format!("{base}/short"),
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

        // Non-HTML content type returns EmptyCacheable without failing.
        let non_html = spawn_http_once(vec![
            "HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nConnection: close\r\n\r\n%PDF-1.7",
        ])
        .await;
        assert_eq!(
            fetch_url_preview_with_policy(&non_html, PreviewFetchPolicy::test_loopback()).await,
            PreviewFetchOutcome::EmptyCacheable
        );

        // Redirect to cloud metadata IP is strictly blocked even under test_loopback!
        let ssrf_redirect = spawn_http_once(vec![
            "HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/latest/meta-data/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        ])
        .await;
        assert_eq!(
            fetch_url_preview_with_policy(&ssrf_redirect, PreviewFetchPolicy::test_loopback())
                .await,
            PreviewFetchOutcome::EmptyCacheable
        );
    }
}
