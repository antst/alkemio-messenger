import QtQuick 6.8

// Shared XSS-safe Clarity text component with clickable standalone `https://` / `http://` autolinks.
// - When no standalone `https?://` URL is present, uses strictly `Text.PlainText` (zero HTML parsing!).
// - When standalone URLs are present, HTML-escapes ALL untrusted characters FIRST (`& < > " '`),
//   then wraps ONLY standalone `https?://` tokens in `<a href="...">` rendered via `Text.StyledText`.
Text {
    id: root

    property string plainText: ""
    signal linkClicked(string url)

    function escapeHtml(raw) {
        return raw.replace(/&/g, "&amp;")
                  .replace(/</g, "&lt;")
                  .replace(/>/g, "&gt;")
                  .replace(/"/g, "&quot;")
                  .replace(/'/g, "&#39;")
    }

    function splitTrailingPunct(url) {
        let core = url
        let tail = ""
        while (core.length > 0) {
            const last = core.charAt(core.length - 1)
            if (last === "." || last === "," || last === ";" || last === ":" ||
                last === "!" || last === "?" || last === "]" || last === "}" ||
                last === ")" || last === ">") {
                // Preserve balanced ')' inside Wikipedia-style URLs
                if (last === ")") {
                    const opens = (core.match(/\(/g) || []).length
                    const closes = (core.match(/\)/g) || []).length
                    if (closes <= opens) break
                }
                tail = last + tail
                core = core.slice(0, -1)
            } else {
                break
            }
        }
        return { core: core, tail: tail }
    }

    function tokenizeLinks(raw) {
        if (!raw || raw.length === 0) return { hasLinks: false, html: "" }
        // Only match standalone `http://` or `https://` (case-insensitive) at start-of-string
        // or after whitespace / `(` / `[`. Rejects attribute-embedded URLs like `<img src='https://evil.example/p.png'>`!
        const re = /(^|[\s(\[])(https?:\/\/[^\s<>'"`]+)/gi
        let hasLinks = false
        let lastIndex = 0
        let out = ""
        let m
        while ((m = re.exec(raw)) !== null) {
            const prefix = m[1]
            const rawUrl = m[2]
            const parts = splitTrailingPunct(rawUrl)
            const cleanUrl = parts.core
            if (cleanUrl.length <= 8) continue
            hasLinks = true
            const before = raw.slice(lastIndex, m.index) + prefix
            out += escapeHtml(before)
            // Qt's Text.StyledText does NOT decode `&amp;` inside `href`, so pass the raw matched URL
            // (regex already excludes quotes, `<`, `>`, backticks, and whitespace) in `href`, while
            // HTML-escaping the visible label and all surrounding text.
            const labelUrl = escapeHtml(cleanUrl)
            out += "<a href=\"" + cleanUrl + "\">" + labelUrl + "</a>"
            if (parts.tail.length > 0) {
                out += escapeHtml(parts.tail)
            }
            lastIndex = re.lastIndex
        }
        if (!hasLinks) return { hasLinks: false, html: raw }
        out += escapeHtml(raw.slice(lastIndex))
        out = out.replace(/\r?\n/g, "<br/>")
        return { hasLinks: true, html: out }
    }

    readonly property var _parsed: tokenizeLinks(plainText)
    readonly property bool hasLinks: _parsed.hasLinks

    textFormat: hasLinks ? Text.StyledText : Text.PlainText
    text: hasLinks ? _parsed.html : plainText
    linkColor: ClarityTokens.accent
    wrapMode: Text.Wrap

    onLinkActivated: (url) => root.linkClicked(url)

    HoverHandler {
        enabled: root.hasLinks
        cursorShape: root.hoveredLink.length > 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
    }
}
