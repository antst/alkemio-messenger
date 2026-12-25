use std::collections::BTreeMap;

use alkemio_domain::{DomainError, DomainResult};
use reqwest::header::{ACCEPT, COOKIE, LOCATION, SET_COOKIE};
use reqwest::redirect::Policy;
use serde::Deserialize;
use url::Url;

#[derive(Debug, Clone, PartialEq, Eq)]
struct CookieEntry {
    value: String,
    secure: bool,
    host_only: bool,
}

/// RFC 6265-compatible cookie jar enforcing `Domain` vs host-only matching,
/// `Path` prefix matching, and the `Secure` attribute.
#[derive(Default, Debug)]
struct SimpleCookieJar {
    /// Keyed by `(domain, path, cookie_name)` -> `CookieEntry`.
    cookies: BTreeMap<(String, String, String), CookieEntry>,
}

impl SimpleCookieJar {
    fn store_from_response(&mut self, url: &Url, headers: &reqwest::header::HeaderMap) {
        let Some(host) = url.host_str() else {
            return;
        };
        let req_host = host.to_ascii_lowercase();
        let default_path = default_cookie_path(url.path());

        for val in headers.get_all(SET_COOKIE) {
            let Ok(raw) = val.to_str() else {
                continue;
            };
            let mut parts = raw.split(';');
            let Some(kv) = parts.next() else {
                continue;
            };
            let Some((name, value)) = kv.split_once('=') else {
                continue;
            };
            let name = name.trim().to_string();
            let value = value.trim().to_string();
            if name.is_empty() {
                continue;
            }

            let mut domain = req_host.clone();
            let mut host_only = true;
            let mut path = default_path.clone();
            let mut secure = false;
            let mut expired = false;

            for attr in parts {
                let attr = attr.trim();
                if attr.eq_ignore_ascii_case("secure") {
                    secure = true;
                } else if let Some((k, v)) = attr.split_once('=') {
                    let k_low = k.trim().to_ascii_lowercase();
                    let v_trimmed = v.trim();
                    if k_low == "domain" && !v_trimmed.is_empty() {
                        let candidate = v_trimmed.trim_start_matches('.').to_ascii_lowercase();
                        // RFC 6265 §5.3: reject Domain attributes that do not domain-match the request host.
                        if domain_matches(&req_host, &candidate) {
                            domain = candidate;
                            host_only = false;
                        }
                    } else if k_low == "path" && v_trimmed.starts_with('/') {
                        path = v_trimmed.to_string();
                    } else if k_low == "max-age" && v_trimmed.parse::<i64>().is_ok_and(|n| n <= 0) {
                        expired = true;
                    }
                }
            }

            let key = (domain, path, name);
            if expired || value.is_empty() {
                self.cookies.remove(&key);
            } else {
                self.cookies.insert(
                    key,
                    CookieEntry {
                        value,
                        secure,
                        host_only,
                    },
                );
            }
        }
    }

    fn header_for(&self, url: &Url) -> Option<String> {
        let host = url.host_str()?.to_ascii_lowercase();
        let req_path = url.path();
        let is_https = url.scheme().eq_ignore_ascii_case("https");

        let mut matched: Vec<(&str, &str, usize)> = self
            .cookies
            .iter()
            .filter(|((domain, path, _), entry)| {
                let host_ok = if entry.host_only {
                    host == *domain
                } else {
                    domain_matches(&host, domain)
                };
                let path_ok = path_matches(req_path, path);
                let secure_ok = !entry.secure || is_https;
                host_ok && path_ok && secure_ok
            })
            .map(|((_, path, name), entry)| (name.as_str(), entry.value.as_str(), path.len()))
            .collect();

        // Longer paths have higher precedence per RFC 6265 §5.4.
        matched.sort_by_key(|a| std::cmp::Reverse(a.2));

        if matched.is_empty() {
            None
        } else {
            Some(
                matched
                    .into_iter()
                    .map(|(k, v, _)| format!("{k}={v}"))
                    .collect::<Vec<_>>()
                    .join("; "),
            )
        }
    }
}

fn default_cookie_path(req_path: &str) -> String {
    if !req_path.starts_with('/') {
        return "/".to_string();
    }
    match req_path.rfind('/') {
        Some(0) | None => "/".to_string(),
        Some(idx) => req_path[..idx].to_string(),
    }
}

fn domain_matches(host: &str, domain: &str) -> bool {
    host == domain || host.ends_with(&format!(".{domain}"))
}

fn path_matches(req_path: &str, cookie_path: &str) -> bool {
    if req_path == cookie_path {
        return true;
    }
    if req_path.starts_with(cookie_path) {
        if cookie_path.ends_with('/') {
            return true;
        }
        if req_path.as_bytes().get(cookie_path.len()) == Some(&b'/') {
            return true;
        }
    }
    false
}

/// Ensures a credential-bearing POST target (`Kratos` login or `Hydra` consent) matches
/// the configured Alkemio identity origin (same scheme, host, and port) so a hostile or
/// misconfigured redirect cannot exfiltrate `email`/`password` or downgrade HTTPS to HTTP.
fn verify_same_identity_origin(target: &Url, allowed_origin: &Url) -> DomainResult<()> {
    let same = target
        .scheme()
        .eq_ignore_ascii_case(allowed_origin.scheme())
        && target.host_str().map(|h| h.to_ascii_lowercase())
            == allowed_origin.host_str().map(|h| h.to_ascii_lowercase())
        && target.port_or_known_default() == allowed_origin.port_or_known_default();
    if !same {
        return Err(DomainError::Protocol(format!(
            "refusing to post credentials/consent to untrusted origin {} (expected {}://{})",
            redact_url(target),
            allowed_origin.scheme(),
            allowed_origin.authority()
        )));
    }
    Ok(())
}

#[derive(Debug, Clone)]
pub struct HeadlessOAuthResult {
    pub callback_url: Url,
    pub consent_page_seen: bool,
    pub consent_page_snippet: Option<String>,
    pub hops: Vec<String>,
}

/// Drives a real Kratos + Hydra browser authorization flow headlessly using an
/// isolated RFC 6265 cookie jar until Hydra redirects to `redirect_uri` (e.g.
/// `http://127.0.0.1:<port>/callback`), then delivers that final GET to the
/// loopback listener so the full loopback path is verified end-to-end.
///
/// Only submits credentials and consent forms to `allowed_identity_origin` (exact
/// scheme + host + port match).
pub async fn drive_headless_oauth(
    authorize_url: &Url,
    allowed_identity_origin: &Url,
    redirect_uri: &Url,
    email: &str,
    password: &str,
) -> DomainResult<HeadlessOAuthResult> {
    let client = reqwest::Client::builder()
        .redirect(Policy::none())
        .build()
        .map_err(|e| DomainError::Network(format!("build headless http client: {e}")))?;

    let mut jar = SimpleCookieJar::default();
    let mut current = authorize_url.clone();
    let mut hops = Vec::new();
    let mut consent_page_seen = false;
    let mut consent_page_snippet = None;
    let mut login_submitted = false;
    let mut consent_submitted = false;

    let redirect_prefix = format!(
        "{}://{}{}",
        redirect_uri.scheme(),
        redirect_uri.authority(),
        redirect_uri.path()
    );

    for step in 0..30 {
        hops.push(format!("#{step} GET {}", redact_url(&current)));

        // Reached the loopback redirect URI: deliver it to the loopback listener and return.
        if current.as_str().starts_with(&redirect_prefix) {
            let _ = client.get(current.clone()).send().await;
            return Ok(HeadlessOAuthResult {
                callback_url: current,
                consent_page_seen,
                consent_page_snippet,
                hops,
            });
        }

        // Case 0: Kratos redirected to the SPA login route (`...?flow=<uuid>`).
        // Handle via Kratos's public JSON flow API directly so backend-only dev stacks
        // (without a running frontend SPA at `/login`) work seamlessly.
        if !login_submitted && let Some(flow_id) = query_param(&current, "flow") {
            verify_same_identity_origin(&current, allowed_identity_origin)?;
            let next_url = submit_kratos_login(
                &client,
                &mut jar,
                &current,
                allowed_identity_origin,
                &flow_id,
                email,
                password,
            )
            .await?;
            login_submitted = true;
            hops.push(format!("#{step} POST kratos-login flow={flow_id}"));
            current = next_url;
            continue;
        }

        let mut req = client.get(current.clone());
        if let Some(cookie) = jar.header_for(&current) {
            req = req.header(COOKIE, cookie);
        }
        let resp = req.send().await.map_err(|e| {
            DomainError::Network(format!("headless GET {}: {e}", redact_url(&current)))
        })?;
        let status = resp.status();
        jar.store_from_response(&current, resp.headers());

        if status.is_redirection() {
            let loc = resp
                .headers()
                .get(LOCATION)
                .and_then(|v| v.to_str().ok())
                .ok_or_else(|| DomainError::Protocol("redirect missing Location header".into()))?;
            current = current.join(loc).map_err(|e| {
                DomainError::Protocol(format!("invalid redirect Location {loc}: {e}"))
            })?;
            continue;
        }

        let body = resp
            .text()
            .await
            .map_err(|e| DomainError::Network(format!("read headless response body: {e}")))?;

        if !status.is_success() {
            return Err(DomainError::Protocol(format!(
                "unexpected HTTP {} at {}: {}",
                status.as_u16(),
                redact_url(&current),
                truncate(&body, 300)
            )));
        }

        // Case 1: Hydra consent page (HTML form with consent_challenge / Continue)
        if !consent_submitted
            && (current.path().contains("consent")
                || body.contains("consent_challenge")
                || body.contains("Continue to"))
            && let Some(form) = parse_html_form(&body)
        {
            consent_page_seen = true;
            consent_page_snippet = Some(truncate(body.trim(), 400));
            let action_url = if form.action.is_empty() {
                current.clone()
            } else {
                current.join(&form.action).map_err(|e| {
                    DomainError::Protocol(format!(
                        "invalid consent form action {}: {e}",
                        form.action
                    ))
                })?
            };
            verify_same_identity_origin(&action_url, allowed_identity_origin)?;

            let mut form_fields: Vec<(String, String)> = form.hidden_inputs.clone();
            if let Some((k, v)) = form.accept_submit {
                form_fields.push((k, v));
            }
            hops.push(format!("#{step} POST consent {}", redact_url(&action_url)));

            let mut post_req = client.post(action_url.clone()).form(&form_fields);
            if let Some(cookie) = jar.header_for(&action_url) {
                post_req = post_req.header(COOKIE, cookie);
            }
            let post_resp = post_req
                .send()
                .await
                .map_err(|e| DomainError::Network(format!("submit consent form: {e}")))?;
            let post_status = post_resp.status();
            jar.store_from_response(&action_url, post_resp.headers());

            if post_status.is_redirection() {
                let loc = post_resp
                    .headers()
                    .get(LOCATION)
                    .and_then(|v| v.to_str().ok())
                    .ok_or_else(|| {
                        DomainError::Protocol("consent POST redirect missing Location".into())
                    })?;
                consent_submitted = true;
                current = action_url.join(loc).map_err(|e| {
                    DomainError::Protocol(format!("invalid consent redirect {loc}: {e}"))
                })?;
                continue;
            }

            let err_body = post_resp.text().await.unwrap_or_default();
            return Err(DomainError::Protocol(format!(
                "consent POST returned HTTP {}: {}",
                post_status.as_u16(),
                truncate(&err_body, 300)
            )));
        }

        // Case 2: Pure HTML login form (fallback if server renders HTML login directly)
        if !login_submitted
            && let Some(form) = parse_html_form(&body)
            && form.has_password_input
        {
            let action_url = if form.action.is_empty() {
                current.clone()
            } else {
                current.join(&form.action).map_err(|e| {
                    DomainError::Protocol(format!("invalid login form action {}: {e}", form.action))
                })?
            };
            verify_same_identity_origin(&action_url, allowed_identity_origin)?;

            let mut fields = form.hidden_inputs;
            fields.push(("identifier".to_string(), email.to_string()));
            fields.push(("password".to_string(), password.to_string()));
            fields.push(("method".to_string(), "password".to_string()));

            let mut post_req = client.post(action_url.clone()).form(&fields);
            if let Some(cookie) = jar.header_for(&action_url) {
                post_req = post_req.header(COOKIE, cookie);
            }
            let post_resp = post_req
                .send()
                .await
                .map_err(|e| DomainError::Network(format!("submit html login form: {e}")))?;
            let post_status = post_resp.status();
            jar.store_from_response(&action_url, post_resp.headers());
            if post_status.is_redirection() {
                let loc = post_resp
                    .headers()
                    .get(LOCATION)
                    .and_then(|v| v.to_str().ok())
                    .ok_or_else(|| {
                        DomainError::Protocol("login POST redirect missing Location".into())
                    })?;
                login_submitted = true;
                current = action_url.join(loc).map_err(|e| {
                    DomainError::Protocol(format!("invalid login redirect {loc}: {e}"))
                })?;
                continue;
            }
            let err_body = post_resp.text().await.unwrap_or_default();
            return Err(DomainError::Protocol(format!(
                "HTML login POST returned HTTP {}: {}",
                post_status.as_u16(),
                truncate(&err_body, 300)
            )));
        }

        return Err(DomainError::Protocol(format!(
            "headless OAuth stalled at {} (HTTP {}): {}",
            redact_url(&current),
            status.as_u16(),
            truncate(&body, 300)
        )));
    }

    Err(DomainError::Protocol(
        "headless OAuth exceeded maximum redirect hops".into(),
    ))
}

#[derive(Debug, Deserialize)]
struct KratosFlow {
    ui: KratosUi,
    return_to: Option<String>,
}

#[derive(Debug, Deserialize)]
struct KratosUi {
    action: String,
    nodes: Vec<KratosNode>,
}

#[derive(Debug, Deserialize)]
struct KratosNode {
    attributes: KratosNodeAttrs,
}

#[derive(Debug, Deserialize)]
struct KratosNodeAttrs {
    name: Option<String>,
    value: Option<serde_json::Value>,
}

async fn submit_kratos_login(
    client: &reqwest::Client,
    jar: &mut SimpleCookieJar,
    page_url: &Url,
    allowed_identity_origin: &Url,
    flow_id: &str,
    email: &str,
    password: &str,
) -> DomainResult<Url> {
    let origin = format!(
        "{}://{}",
        allowed_identity_origin.scheme(),
        allowed_identity_origin.authority()
    );
    let candidate_paths = [
        format!("{origin}/ory/kratos/public/self-service/login/flows?id={flow_id}"),
        format!("{origin}/kratos/self-service/login/flows?id={flow_id}"),
        format!("{origin}/self-service/login/flows?id={flow_id}"),
        format!("{origin}/.ory/kratos/public/self-service/login/flows?id={flow_id}"),
    ];

    let mut flow: Option<KratosFlow> = None;
    let mut last_err = String::new();

    for candidate in &candidate_paths {
        let Ok(url) = Url::parse(candidate) else {
            continue;
        };
        let mut req = client.get(url.clone()).header(ACCEPT, "application/json");
        if let Some(cookie) = jar.header_for(&url) {
            req = req.header(COOKIE, cookie);
        }
        match req.send().await {
            Ok(resp) if resp.status().is_success() => {
                jar.store_from_response(&url, resp.headers());
                match resp.json::<KratosFlow>().await {
                    Ok(parsed) => {
                        flow = Some(parsed);
                        break;
                    }
                    Err(e) => last_err = format!("{candidate}: parse json: {e}"),
                }
            }
            Ok(resp) => {
                last_err = format!("{candidate}: HTTP {}", resp.status().as_u16());
            }
            Err(e) => last_err = format!("{candidate}: {e}"),
        }
    }

    let flow = flow.ok_or_else(|| {
        DomainError::Protocol(format!(
            "failed to load Kratos login flow {flow_id}: {last_err}"
        ))
    })?;

    let csrf_token = flow
        .ui
        .nodes
        .iter()
        .find(|n| n.attributes.name.as_deref() == Some("csrf_token"))
        .and_then(|n| n.attributes.value.as_ref())
        .and_then(|v| v.as_str())
        .map(str::to_string);

    let action_url = page_url.join(&flow.ui.action).map_err(|e| {
        DomainError::Protocol(format!("invalid Kratos action {}: {e}", flow.ui.action))
    })?;
    verify_same_identity_origin(&action_url, allowed_identity_origin)?;

    let mut form_fields = vec![
        ("method".to_string(), "password".to_string()),
        ("identifier".to_string(), email.to_string()),
        ("password".to_string(), password.to_string()),
    ];
    if let Some(csrf) = csrf_token {
        form_fields.push(("csrf_token".to_string(), csrf));
    }

    let mut req = client.post(action_url.clone()).form(&form_fields);
    if let Some(cookie) = jar.header_for(&action_url) {
        req = req.header(COOKIE, cookie);
    }
    let resp = req
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("submit Kratos password login: {e}")))?;
    let status = resp.status();
    jar.store_from_response(&action_url, resp.headers());

    if status.is_redirection() {
        let loc = resp
            .headers()
            .get(LOCATION)
            .and_then(|v| v.to_str().ok())
            .ok_or_else(|| {
                DomainError::Protocol("Kratos login redirect missing Location header".into())
            })?;
        return action_url
            .join(loc)
            .map_err(|e| DomainError::Protocol(format!("invalid Kratos redirect {loc}: {e}")));
    }

    if status.is_success()
        && let Some(ret) = flow.return_to
    {
        return page_url
            .join(&ret)
            .map_err(|e| DomainError::Protocol(format!("invalid Kratos return_to {ret}: {e}")));
    }

    let body = resp.text().await.unwrap_or_default();
    Err(DomainError::Unauthenticated(format!(
        "Kratos login failed (HTTP {}): {}",
        status.as_u16(),
        truncate(&body, 300)
    )))
}

#[derive(Debug, Clone)]
struct ParsedHtmlForm {
    action: String,
    hidden_inputs: Vec<(String, String)>,
    accept_submit: Option<(String, String)>,
    has_password_input: bool,
}

fn parse_html_form(html: &str) -> Option<ParsedHtmlForm> {
    let lower = html.to_ascii_lowercase();
    let form_start = lower.find("<form")?;
    let form_open_end = lower[form_start..].find('>')? + form_start;
    let form_tag = &html[form_start..=form_open_end];
    let action = extract_attr(form_tag, "action").unwrap_or_default();

    let form_end = lower[form_open_end..]
        .find("</form>")
        .map(|i| form_open_end + i)
        .unwrap_or(html.len());
    let inner = &html[form_open_end + 1..form_end];

    let mut hidden_inputs = Vec::new();
    let mut accept_submit = None;
    let mut has_password_input = false;

    for tag in iter_tags(inner) {
        let tag_low = tag.to_ascii_lowercase();
        if tag_low.starts_with("<input") {
            let input_type = extract_attr(tag, "type")
                .unwrap_or_else(|| "text".into())
                .to_ascii_lowercase();
            let name = extract_attr(tag, "name");
            let value = extract_attr(tag, "value").unwrap_or_default();
            if input_type == "hidden"
                && let Some(name) = name
            {
                hidden_inputs.push((name, value));
            } else if input_type == "password" {
                has_password_input = true;
            } else if input_type == "submit"
                && let Some(name) = name
                && is_accept_value(&value)
            {
                accept_submit = Some((name, value));
            }
        } else if tag_low.starts_with("<button") {
            let btn_type = extract_attr(tag, "type")
                .unwrap_or_else(|| "submit".into())
                .to_ascii_lowercase();
            if btn_type == "submit"
                && let Some(name) = extract_attr(tag, "name")
            {
                let value = extract_attr(tag, "value").unwrap_or_default();
                if is_accept_value(&value) {
                    accept_submit = Some((name, value));
                }
            }
        }
    }

    Some(ParsedHtmlForm {
        action,
        hidden_inputs,
        accept_submit,
        has_password_input,
    })
}

fn is_accept_value(value: &str) -> bool {
    let low = value.to_ascii_lowercase();
    !low.contains("cancel") && !low.contains("deny") && !low.contains("reject")
}

fn iter_tags(html: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(start) = rest.find('<') {
        let slice = &rest[start..];
        let Some(end) = slice.find('>') else {
            break;
        };
        out.push(&slice[..=end]);
        rest = &slice[end + 1..];
    }
    out
}

fn extract_attr(tag: &str, attr_name: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    let needle = format!("{attr_name}=");
    let mut offset = 0;
    while let Some(pos) = lower[offset..].find(&needle) {
        let abs = offset + pos;
        let preceded_ok = abs == 0
            || lower.as_bytes()[abs - 1].is_ascii_whitespace()
            || lower.as_bytes()[abs - 1] == b'<';
        offset = abs + needle.len();
        if !preceded_ok {
            continue;
        }
        let rest = tag[offset..].trim_start();
        if let Some(stripped) = rest.strip_prefix('"') {
            let end = stripped.find('"')?;
            return Some(html_unescape(&stripped[..end]));
        }
        if let Some(stripped) = rest.strip_prefix('\'') {
            let end = stripped.find('\'')?;
            return Some(html_unescape(&stripped[..end]));
        }
        let end = rest
            .find(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/')
            .unwrap_or(rest.len());
        return Some(html_unescape(&rest[..end]));
    }
    None
}

fn html_unescape(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}

fn query_param(url: &Url, name: &str) -> Option<String> {
    url.query_pairs()
        .find(|(k, _)| k == name)
        .map(|(_, v)| v.into_owned())
}

fn redact_url(url: &Url) -> String {
    format!("{}://{}{}", url.scheme(), url.authority(), url.path())
}

fn truncate(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        s.to_string()
    } else {
        let prefix: String = s.chars().take(max).collect();
        format!("{prefix}...")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_consent_form_picking_continue_over_cancel() {
        let html = r#"
        <html><body>
          <h1>Continue to Alkemio?</h1>
          <form method="POST" action="/api/oidc/consent?consent_challenge=ch-1&amp;x=1">
            <input type="hidden" name="consent_challenge" value="ch-1" />
            <input type="hidden" name="csrf" value="tok-42" />
            <button type="submit" name="decision" value="cancel">Cancel</button>
            <button type="submit" name="decision" value="continue">Continue</button>
          </form>
        </body></html>
        "#;
        let form = parse_html_form(html).unwrap();
        assert_eq!(form.action, "/api/oidc/consent?consent_challenge=ch-1&x=1");
        assert_eq!(
            form.hidden_inputs,
            vec![
                ("consent_challenge".to_string(), "ch-1".to_string()),
                ("csrf".to_string(), "tok-42".to_string())
            ]
        );
        assert_eq!(
            form.accept_submit,
            Some(("decision".to_string(), "continue".to_string()))
        );
    }

    #[test]
    fn cookie_jar_enforces_secure_path_and_host_only_scoping() {
        let mut jar = SimpleCookieJar::default();
        let https_kratos = Url::parse("https://alkem.io/ory/kratos/login").unwrap();
        let mut h = reqwest::header::HeaderMap::new();
        h.append(
            SET_COOKIE,
            "sec_tok=secret; Path=/ory/kratos; Secure; HttpOnly"
                .parse()
                .unwrap(),
        );
        h.append(SET_COOKIE, "host_only=h1; Path=/ory".parse().unwrap());
        h.append(
            SET_COOKIE,
            "sub_ok=s1; Domain=alkem.io; Path=/".parse().unwrap(),
        );
        jar.store_from_response(&https_kratos, &h);

        // HTTPS matching path receives all three
        let header_https = jar
            .header_for(&Url::parse("https://alkem.io/ory/kratos/flows").unwrap())
            .unwrap();
        assert!(header_https.contains("sec_tok=secret"));
        assert!(header_https.contains("host_only=h1"));
        assert!(header_https.contains("sub_ok=s1"));

        // HTTP downgrade NEVER receives Secure cookie
        let header_http = jar
            .header_for(&Url::parse("http://alkem.io/ory/kratos/flows").unwrap())
            .unwrap();
        assert!(!header_http.contains("sec_tok=secret"));
        assert!(header_http.contains("host_only=h1"));

        // Different path (/api/oidc) does NOT receive /ory/kratos or /ory cookies
        let header_other_path = jar
            .header_for(&Url::parse("https://alkem.io/api/oidc/consent").unwrap())
            .unwrap();
        assert!(!header_other_path.contains("sec_tok"));
        assert!(!header_other_path.contains("host_only"));
        assert!(header_other_path.contains("sub_ok=s1"));

        // Subdomain does NOT receive host_only cookie, only explicit Domain cookie
        let header_sub = jar
            .header_for(&Url::parse("https://sub.alkem.io/ory/kratos").unwrap())
            .unwrap();
        assert!(!header_sub.contains("host_only"));
        assert!(header_sub.contains("sub_ok=s1"));
    }

    #[test]
    fn credential_destination_rejects_cross_origin_and_scheme_downgrade() {
        let allowed = Url::parse("https://alkem.io").unwrap();
        verify_same_identity_origin(
            &Url::parse("https://alkem.io/ory/kratos").unwrap(),
            &allowed,
        )
        .unwrap();
        assert!(
            verify_same_identity_origin(
                &Url::parse("http://alkem.io/ory/kratos").unwrap(),
                &allowed
            )
            .is_err()
        );
        assert!(
            verify_same_identity_origin(
                &Url::parse("https://evil.example/ory/kratos").unwrap(),
                &allowed
            )
            .is_err()
        );
    }
}
