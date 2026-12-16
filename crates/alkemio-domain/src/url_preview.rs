use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use url::{Host, Url};

use crate::UrlPreview;
use crate::formatting::decode_html_entities;

const MAX_SCAN_BYTES: usize = 128 * 1024;
const MAX_TITLE_CHARS: usize = 200;
const MAX_DESCRIPTION_CHARS: usize = 400;
const MAX_SITE_NAME_CHARS: usize = 80;

/// Fail-closed check returning `true` ONLY for globally reachable public unicast IP addresses
/// per IANA IPv4 & IPv6 Special-Purpose Address Registries.
/// Rejects loopback, RFC 1918 private, CGNAT (`100.64.0.0/10`), link-local / cloud metadata
/// (`169.254.0.0/16`, `fe80::/10`), unique local (`fc00::/7`), multicast, broadcast,
/// documentation (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`, `2001:db8::/32`,
/// `3fff::/20`), IETF protocol assignments (`192.0.0.0/24`, `2001::/23` including Teredo,
/// benchmarking `2001:2::/48`, AMT, ORCHID), benchmarking (`198.18.0.0/15`), 6to4 (`192.88.99.0/24`,
/// `2002::/16`), unspecified, NAT64, and reserved ranges.
pub fn is_public_unicast_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_unicast_ipv4(v4),
        IpAddr::V6(v6) => is_public_unicast_ipv6(v6),
    }
}

fn is_public_unicast_ipv4(v4: Ipv4Addr) -> bool {
    let [a, b, c, _d] = v4.octets();
    if a == 0 // 0.0.0.0/8 ("this network")
        || a == 10 // 10.0.0.0/8 (RFC 1918)
        || (a == 100 && (64..=127).contains(&b)) // 100.64.0.0/10 (CGNAT RFC 6598)
        || a == 127 // 127.0.0.0/8 (loopback)
        || (a == 169 && b == 254) // 169.254.0.0/16 (link-local / cloud metadata)
        || (a == 172 && (16..=31).contains(&b)) // 172.16.0.0/12 (RFC 1918)
        || (a == 192 && b == 0 && c == 0) // 192.0.0.0/24 (IETF protocol assignments)
        || (a == 192 && b == 0 && c == 2) // 192.0.2.0/24 (TEST-NET-1)
        || (a == 192 && b == 88 && c == 99) // 192.88.99.0/24 (deprecated 6to4 relay anycast)
        || (a == 192 && b == 168) // 192.168.0.0/16 (RFC 1918)
        || (a == 198 && (18..=19).contains(&b)) // 198.18.0.0/15 (benchmarking)
        || (a == 198 && b == 51 && c == 100) // 198.51.100.0/24 (TEST-NET-2)
        || (a == 203 && b == 0 && c == 113) // 203.0.113.0/24 (TEST-NET-3)
        || a >= 224
    // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved + 255.255.255.255 broadcast
    {
        return false;
    }
    true
}

fn is_public_unicast_ipv6(v6: Ipv6Addr) -> bool {
    if v6.is_unspecified() || v6.is_loopback() || v6.is_multicast() {
        return false;
    }
    if let Some(mapped) = v6.to_ipv4_mapped() {
        return is_public_unicast_ipv4(mapped);
    }
    let segs = v6.segments();
    // Fail-closed: only allow IANA Global Unicast (`2000::/3`), minus all non-globally-reachable
    // IANA Special-Purpose IPv6 prefixes inside `2000::/3`:
    // - `2001::/23` (IETF Protocol Assignments: Teredo `2001::/32`, PCP/TURN anycast,
    //   Benchmarking `2001:2::/48`, AMT `2001:3::/32`, AS112 `2001:4:112::/48`,
    //   ORCHID/ORCHIDv2 `2001:10::/28`..`2001:20::/28`, DRIP `2001:30::/28`, etc.)
    // - `2001:db8::/32` (Documentation, RFC 3849)
    // - `2002::/16` (6to4, RFC 3056 / deprecated)
    // - `3fff::/20` (Documentation, RFC 9637)
    if (segs[0] & 0xe000) != 0x2000 {
        return false;
    }
    if segs[0] == 0x2001 && (segs[1] < 0x0200 || segs[1] == 0x0db8) {
        return false;
    }
    if segs[0] == 0x2002 {
        return false;
    }
    if segs[0] == 0x3fff && (segs[1] & 0xf000) == 0x0000 {
        return false;
    }
    true
}

/// Validates and normalizes an external HTTP(S) URL for safe preview fetching.
/// Strips fragments, rejects credentials, rejects local-only hostnames (`.localhost`, `.local`,
/// `.internal`), and rejects literal non-public IP addresses.
pub fn sanitize_external_preview_url(raw: &str) -> Option<Url> {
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
        Host::Domain(domain) => {
            let lower = domain.trim_end_matches('.').to_ascii_lowercase();
            if lower.is_empty()
                || lower == "localhost"
                || lower.ends_with(".localhost")
                || lower.ends_with(".local")
                || lower.ends_with(".internal")
            {
                return None;
            }
        }
        Host::Ipv4(v4) => {
            if !is_public_unicast_ipv4(v4) {
                return None;
            }
        }
        Host::Ipv6(v6) => {
            if !is_public_unicast_ipv6(v6) {
                return None;
            }
        }
    }
    parsed.set_fragment(None);
    Some(parsed)
}

/// Pure, strict-O(N) stateful HTML `<head>` OpenGraph / Twitter Card / `<title>` extractor.
/// Properly skips comments and raw-text elements (`<script>`, `<style>`, `<textarea>`, `<xmp>`)
/// so embedded strings like `"</head>"` or `"<body>"` never truncate metadata and malformed
/// unclosed tags never rescan suffixes quadratically.
/// Returns `None` when neither a non-empty `title` nor `description` can be extracted.
pub fn extract_html_url_preview(
    requested_url: &str,
    final_url: &str,
    html: &str,
    fetched_at_ms: i64,
) -> Option<UrlPreview> {
    let base_url = Url::parse(final_url).ok();
    let scan_end = floor_char_boundary(html, html.len().min(MAX_SCAN_BYTES));
    let slice = &html[..scan_end];

    let mut og_title: Option<String> = None;
    let mut twitter_title: Option<String> = None;
    let mut html_title: Option<String> = None;

    let mut og_desc: Option<String> = None;
    let mut twitter_desc: Option<String> = None;
    let mut meta_desc: Option<String> = None;

    let mut og_site_name: Option<String> = None;
    let mut og_image: Option<String> = None;
    let mut twitter_image: Option<String> = None;
    let mut og_url: Option<String> = None;

    let mut rest = slice;
    while let Some(lt) = rest.find('<') {
        rest = &rest[lt + 1..];
        // Skip HTML comments (`<!-- ... -->`) in O(1) slice jump.
        if let Some(after_comment_open) = rest.strip_prefix("!--") {
            if let Some(end_comment) = after_comment_open.find("-->") {
                rest = &after_comment_open[end_comment + 3..];
                continue;
            } else {
                break;
            }
        }
        let Some(gt) = find_tag_end(rest) else {
            break;
        };
        let tag = &rest[..gt];
        rest = &rest[gt + 1..];

        let trimmed = tag.trim_start();
        if trimmed.is_empty() || trimmed.starts_with('!') || trimmed.starts_with('?') {
            continue;
        }
        let is_closing = trimmed.starts_with('/');
        let name_src = trimmed.trim_start_matches('/').trim_start();
        let name_end = name_src
            .find(|c: char| c.is_ascii_whitespace() || c == '/')
            .unwrap_or(name_src.len());
        let tag_name = &name_src[..name_end];
        let is_self_closing = trimmed.trim_end().ends_with('/');

        if is_closing {
            if tag_name.eq_ignore_ascii_case("head") {
                break;
            }
            continue;
        }

        if tag_name.eq_ignore_ascii_case("body") {
            break;
        }

        // Raw-text elements inside `<head>`: skip directly to their true closing tag so strings
        // like `"</head>"` or `"<body>"` inside `<script>` / `<style>` never terminate `<head>`;
        // per HTML5 raw-text rules, an unclosed raw-text element consumes to EOF (`break`),
        // guaranteeing strict O(N) runtime even on thousands of repeated unclosed openers.
        if !is_self_closing {
            let raw_close = if tag_name.eq_ignore_ascii_case("script") {
                Some("</script")
            } else if tag_name.eq_ignore_ascii_case("style") {
                Some("</style")
            } else if tag_name.eq_ignore_ascii_case("textarea") {
                Some("</textarea")
            } else if tag_name.eq_ignore_ascii_case("xmp") {
                Some("</xmp")
            } else {
                None
            };
            if let Some(close_tag) = raw_close {
                if let Some(after_close) = skip_raw_text_element(rest, close_tag) {
                    rest = after_close;
                    continue;
                } else {
                    break;
                }
            }
        }

        if !is_self_closing && tag_name.eq_ignore_ascii_case("title") {
            if let Some(close_idx) = find_closing_tag_start(rest, "</title") {
                if html_title.is_none() {
                    html_title = normalize_text(&rest[..close_idx], MAX_TITLE_CHARS);
                }
                if let Some(after_close) = skip_raw_text_element(&rest[close_idx..], "</title") {
                    rest = after_close;
                } else {
                    break;
                }
            } else {
                // Per HTML5 RCDATA rules, an unclosed `<title>` consumes to EOF.
                break;
            }
            continue;
        }

        if tag_name.eq_ignore_ascii_case("meta") {
            let attrs = parse_meta_attributes(&name_src[name_end..]);
            let Some(raw_content) = attrs.content else {
                continue;
            };
            let key = attrs.property.or(attrs.name);
            let Some(key) = key else {
                continue;
            };
            if key.eq_ignore_ascii_case("og:title") {
                if og_title.is_none() {
                    og_title = normalize_text(&raw_content, MAX_TITLE_CHARS);
                }
            } else if key.eq_ignore_ascii_case("twitter:title") {
                if twitter_title.is_none() {
                    twitter_title = normalize_text(&raw_content, MAX_TITLE_CHARS);
                }
            } else if key.eq_ignore_ascii_case("og:description") {
                if og_desc.is_none() {
                    og_desc = normalize_text(&raw_content, MAX_DESCRIPTION_CHARS);
                }
            } else if key.eq_ignore_ascii_case("twitter:description") {
                if twitter_desc.is_none() {
                    twitter_desc = normalize_text(&raw_content, MAX_DESCRIPTION_CHARS);
                }
            } else if key.eq_ignore_ascii_case("description") {
                if meta_desc.is_none() {
                    meta_desc = normalize_text(&raw_content, MAX_DESCRIPTION_CHARS);
                }
            } else if key.eq_ignore_ascii_case("og:site_name") {
                if og_site_name.is_none() {
                    og_site_name = normalize_text(&raw_content, MAX_SITE_NAME_CHARS);
                }
            } else if key.eq_ignore_ascii_case("og:image")
                || key.eq_ignore_ascii_case("og:image:secure_url")
            {
                if og_image.is_none() {
                    og_image = resolve_preview_url(&raw_content, base_url.as_ref());
                }
            } else if key.eq_ignore_ascii_case("twitter:image") {
                if twitter_image.is_none() {
                    twitter_image = resolve_preview_url(&raw_content, base_url.as_ref());
                }
            } else if key.eq_ignore_ascii_case("og:url") && og_url.is_none() {
                og_url = resolve_preview_url(&raw_content, base_url.as_ref());
            }
        }
    }

    let title = og_title.or(twitter_title).or(html_title);
    let description = og_desc.or(twitter_desc).or(meta_desc);
    if title.is_none() && description.is_none() {
        return None;
    }

    let site_name = og_site_name.or_else(|| {
        base_url
            .as_ref()
            .and_then(|u| u.host_str())
            .map(|h| h.strip_prefix("www.").unwrap_or(h).to_string())
            .filter(|h| !h.is_empty())
    });

    let canonical_url = og_url.unwrap_or_else(|| final_url.to_string());
    let image_url = og_image.or(twitter_image);

    Some(UrlPreview {
        url: requested_url.to_string(),
        canonical_url,
        site_name,
        title,
        description,
        image_url,
        image_local_path: None,
        fetched_at_ms,
    })
}

/// Finds the start index of a genuine HTML closing tag like `</script` (followed by whitespace,
/// `/`, or `>`) in O(N) single pass.
fn find_closing_tag_start(haystack: &str, needle_lower: &str) -> Option<usize> {
    let hb = haystack.as_bytes();
    let nb = needle_lower.as_bytes();
    if nb.is_empty() || nb.len() > hb.len() {
        return None;
    }
    let mut i = 0;
    while i + nb.len() <= hb.len() {
        if hb[i..i + nb.len()].eq_ignore_ascii_case(nb) {
            let next = hb.get(i + nb.len()).copied();
            if next.is_none_or(|b| b == b'>' || b == b'/' || b.is_ascii_whitespace()) {
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

fn skip_raw_text_element<'a>(rest: &'a str, close_tag_lower: &str) -> Option<&'a str> {
    let start = find_closing_tag_start(rest, close_tag_lower)?;
    let after_name = &rest[start + close_tag_lower.len()..];
    let gt = after_name.find('>')?;
    Some(&after_name[gt + 1..])
}

#[derive(Default)]
struct MetaAttrs {
    property: Option<String>,
    name: Option<String>,
    content: Option<String>,
}

fn parse_meta_attributes(mut rest: &str) -> MetaAttrs {
    let mut attrs = MetaAttrs::default();
    while !rest.is_empty() {
        rest = rest.trim_start();
        if rest.is_empty() || rest.starts_with('/') {
            break;
        }
        let name_end = rest
            .find(|c: char| c.is_ascii_whitespace() || c == '=' || c == '/')
            .unwrap_or(rest.len());
        if name_end == 0 {
            break;
        }
        let attr_name = &rest[..name_end];
        rest = rest[name_end..].trim_start();
        let attr_val = if let Some(after_eq) = rest.strip_prefix('=') {
            let after_eq = after_eq.trim_start();
            if let Some(q) = after_eq
                .as_bytes()
                .first()
                .copied()
                .filter(|&b| b == b'"' || b == b'\'')
            {
                let inner = &after_eq[1..];
                if let Some(close) = inner.find(q as char) {
                    let val = &inner[..close];
                    rest = &inner[close + 1..];
                    Some(val)
                } else {
                    rest = "";
                    None
                }
            } else {
                let end = after_eq
                    .find(|c: char| c.is_ascii_whitespace())
                    .unwrap_or(after_eq.len());
                let val = &after_eq[..end];
                rest = &after_eq[end..];
                Some(val)
            }
        } else {
            None
        };

        if let Some(raw_val) = attr_val {
            if attr_name.eq_ignore_ascii_case("property") {
                attrs.property = Some(raw_val.trim().to_string());
            } else if attr_name.eq_ignore_ascii_case("name") {
                attrs.name = Some(raw_val.trim().to_string());
            } else if attr_name.eq_ignore_ascii_case("content") {
                attrs.content = Some(raw_val.to_string());
            }
        }
    }
    attrs
}

fn resolve_preview_url(raw: &str, base: Option<&Url>) -> Option<String> {
    let decoded = decode_html_entities(raw.trim());
    let candidate = decoded.trim();
    if candidate.is_empty() || candidate.len() > 2048 {
        return None;
    }
    let resolved = match Url::parse(candidate) {
        Ok(u) => u,
        Err(_) => base?.join(candidate).ok()?,
    };
    sanitize_external_preview_url(resolved.as_str()).map(|u| u.to_string())
}

fn normalize_text(raw: &str, max_chars: usize) -> Option<String> {
    let decoded = decode_html_entities(raw);
    let mut out = String::new();
    let mut prev_ws = true;
    for ch in decoded.chars() {
        if ch.is_control() && !ch.is_whitespace() {
            continue;
        }
        if ch.is_whitespace() {
            if !prev_ws {
                out.push(' ');
                prev_ws = true;
            }
        } else {
            out.push(ch);
            prev_ws = false;
        }
    }
    let trimmed = out.trim();
    if trimmed.is_empty() {
        return None;
    }
    let mut chars = trimmed.chars();
    let truncated: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        Some(format!("{}…", truncated.trim_end()))
    } else {
        Some(truncated)
    }
}

fn find_tag_end(input: &str) -> Option<usize> {
    let bytes = input.as_bytes();
    let mut quote: Option<u8> = None;
    for (i, &b) in bytes.iter().enumerate() {
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'"' || b == b'\'' => quote = Some(b),
            None if b == b'>' => return Some(i),
            None => {}
        }
    }
    None
}

fn floor_char_boundary(s: &str, mut idx: usize) -> usize {
    if idx >= s.len() {
        return s.len();
    }
    while idx > 0 && !s.is_char_boundary(idx) {
        idx -= 1;
    }
    idx
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn public_ip_allowlist_blocks_all_private_loopback_metadata_and_iana_special_ranges() {
        // Blocked IPv4
        for ip in [
            "0.0.0.0",
            "10.0.0.1",
            "100.64.0.1",
            "127.0.0.1",
            "169.254.169.254",
            "172.16.0.1",
            "172.31.255.254",
            "192.0.0.1",
            "192.0.2.1",
            "192.88.99.1",
            "192.168.1.1",
            "198.18.0.1",
            "198.51.100.1",
            "203.0.113.1",
            "224.0.0.1",
            "240.0.0.1",
            "255.255.255.255",
        ] {
            let parsed: IpAddr = ip.parse().unwrap();
            assert!(!is_public_unicast_ip(parsed), "must block {ip}");
        }

        // Allowed public IPv4
        for ip in ["1.1.1.1", "8.8.8.8", "93.184.216.34", "172.32.0.1"] {
            let parsed: IpAddr = ip.parse().unwrap();
            assert!(is_public_unicast_ip(parsed), "must allow {ip}");
        }

        // Blocked IPv6 (including IANA 2001::/23 benchmarking/ORCHID/Teredo, 2001:db8::/32,
        // 2002::/16, RFC 9637 3fff::/20, ULA, link-local, NAT64, mapped private IPv4)
        for ip in [
            "::",
            "::1",
            "::ffff:127.0.0.1",
            "::ffff:169.254.169.254",
            "::ffff:10.0.0.1",
            "fc00::1",
            "fd12:3456::1",
            "fe80::1",
            "ff02::1",
            "64:ff9b::127.0.0.1",
            "2001::1",
            "2001:2::1",
            "2001:3::1",
            "2001:10::1",
            "2001:20::1",
            "2001:1ff:ffff::1",
            "2001:db8::1",
            "2002:7f00:0001::1",
            "3fff::1",
            "3fff:0fff:ffff::1",
        ] {
            let parsed: IpAddr = ip.parse().unwrap();
            assert!(!is_public_unicast_ip(parsed), "must block {ip}");
            assert!(
                sanitize_external_preview_url(&format!("https://[{ip}]/")).is_none(),
                "sanitize_external_preview_url must reject [{ip}]"
            );
        }

        // Allowed public IPv6 & mapped public IPv4
        for ip in [
            "2606:4700:4700::1111",
            "2001:4860:4860::8888",
            "::ffff:93.184.216.34",
        ] {
            let parsed: IpAddr = ip.parse().unwrap();
            assert!(is_public_unicast_ip(parsed), "must allow {ip}");
        }
    }

    #[test]
    fn extracts_opengraph_across_scripts_comments_and_stays_linear_on_malformed_titles() {
        let html = r#"
        <!doctype html>
        <html>
        <head>
          <!-- </head><body> fake comment -->
          <script>const html = "</head><body><meta property='og:title' content='Fake'/>";</script>
          <style>.x::after { content: "</head>"; }</style>
          <title>Fallback Title</title>
          <meta property="og:site_name" content="Alkemio &amp; Partners" />
          <meta property="og:title" content="  Alkemio   Messenger &mdash; Native  " />
          <meta property="og:description" content="Fast Rust + SwiftUI chat." />
          <meta property="og:image" content="/assets/og-card.png" />
          <meta property="og:url" content="https://alkem.io/messenger#section" />
        </head>
        <body><meta property="og:title" content="Ignored body meta" /></body>
        </html>
        "#;

        let preview = extract_html_url_preview(
            "https://alkem.io/messenger",
            "https://alkem.io/messenger",
            html,
            12345,
        )
        .expect("preview");

        assert_eq!(preview.site_name.as_deref(), Some("Alkemio & Partners"));
        assert_eq!(preview.title.as_deref(), Some("Alkemio Messenger — Native"));
        assert_eq!(
            preview.description.as_deref(),
            Some("Fast Rust + SwiftUI chat.")
        );
        assert_eq!(
            preview.image_url.as_deref(),
            Some("https://alkem.io/assets/og-card.png")
        );
        assert_eq!(preview.canonical_url, "https://alkem.io/messenger");

        // Unsafe og:image (loopback/metadata/javascript) must be dropped while keeping text metadata.
        let unsafe_img_html = r#"
        <html><head>
          <title>Safe Title</title>
          <meta property="og:image" content="http://169.254.169.254/latest/meta-data" />
          <meta name="twitter:image" content="javascript:alert(1)" />
        </head></html>
        "#;
        let preview2 = extract_html_url_preview(
            "https://example.org/post",
            "https://example.org/post",
            unsafe_img_html,
            12345,
        )
        .expect("preview2");
        assert_eq!(preview2.title.as_deref(), Some("Safe Title"));
        assert_eq!(preview2.site_name.as_deref(), Some("example.org"));
        assert_eq!(preview2.image_url, None);

        // Adversarial O(N) test: 10,000 unclosed `<title>` and `<script>` tags MUST finish fast!
        let malformed = format!("{}{}", "<title>".repeat(10_000), "<script>".repeat(5_000));
        let started = std::time::Instant::now();
        assert!(
            extract_html_url_preview("https://example.org", "https://example.org", &malformed, 1)
                .is_none()
        );
        assert!(
            started.elapsed() < std::time::Duration::from_millis(500),
            "malformed HTML head scan took too long: {:?}",
            started.elapsed()
        );
    }

    #[test]
    fn returns_none_when_no_title_or_description() {
        let empty = "<html><head><meta charset=\"utf-8\"></head><body>Hello</body></html>";
        assert!(
            extract_html_url_preview("https://example.org", "https://example.org", empty, 1)
                .is_none()
        );
    }
}
