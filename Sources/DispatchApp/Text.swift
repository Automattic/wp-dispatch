import SwiftUI

/// A list or comment font size at the reader's text size (⌘+ / ⌘−). Views that use it observe the
/// controller, so they redraw when it changes.
@MainActor func ts(_ size: CGFloat) -> CGFloat { size * PanelController.textScale }

/// "now", "5m", "3h", "2d", then "Dec 4": rows and the list header.
func shortTime(_ date: Date) -> String {
    let s = Date.now.timeIntervalSince(date)
    switch s {
    case ..<60: return "now"
    case ..<3600: return "\(Int(s / 60))m"
    case ..<86_400: return "\(Int(s / 3600))h"
    case ..<604_800: return "\(Int(s / 86_400))d"
    default: return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

extension String {
    /// Like `plainText`, but keeps paragraph and line breaks (for comments).
    var commentText: String {
        let marked = replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</li>|</blockquote>"#, with: "¶¶",
                                          options: .regularExpression)
        return marked.plainText
            .replacingOccurrences(of: #"\s*¶¶\s*"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cheap HTML → text for list rows: strips tags and decodes common entities.
    /// (NSAttributedString's HTML importer is far too slow to run per row.)
    var plainText: String {
        guard contains("<") || contains("&") else { return self }
        var s = replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": " ",
                     "&hellip;": "…", "&ndash;": "–", "&mdash;": "—", "&rsquo;": "’", "&lsquo;": "‘",
                     "&rdquo;": "”", "&ldquo;": "“"]
        for (k, v) in named { s = s.replacingOccurrences(of: k, with: v) }
        while let r = s.range(of: "&#(x?)([0-9a-fA-F]+);", options: .regularExpression) {
            let body = s[r].dropFirst(2).dropLast()
            let value = body.hasPrefix("x") ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
            s.replaceSubrange(r, with: value.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
