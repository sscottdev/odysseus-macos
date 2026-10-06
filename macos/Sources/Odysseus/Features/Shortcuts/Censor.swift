import SwiftUI

/// Sensitive Blur (censor.js): finds emails, API keys, tokens, credentials, private keys,
/// long hashes, JWTs and internal IPs. Features adopt `.censored(text: text)` (or `.censored()` for always-private views);
/// the toggle is View → Sensitive Blur / Settings → Appearance (`odysseus-sensitive-blur`).
enum Censor {
    /// censor.js PATTERNS, same order and flags.
    static let patterns: [NSRegularExpression] = [
        (#"\b[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}\b"#, []),
        (#"\b(sk-[a-zA-Z0-9]{20,}|pk-[a-zA-Z0-9]{20,}|ghp_[a-zA-Z0-9]{36,}|gho_[a-zA-Z0-9]{36,}|glpat-[a-zA-Z0-9\-_]{20,}|xox[bpras]-[a-zA-Z0-9\-]{10,}|npm_[a-zA-Z0-9]{36,}|AKIA[A-Z0-9]{12,})\b"#, []),
        (#"Bearer\s+[A-Za-z0-9._\-]{20,}"#, []),
        (#"(?:password|passwd|secret|api[_\-]?key|access[_\-]?token|auth[_\-]?token|private[_\-]?key|client[_\-]?secret)[\s]*[:=]\s*["']?[^\s"'<]{4,}["']?"#, [.caseInsensitive]),
        (#"(?:password|passwd|secret|api[_\-]?key|access[_\-]?token|auth[_\-]?token|private[_\-]?key|client[_\-]?secret)\s{2,}[^\s<]{4,}"#, [.caseInsensitive]),
        (#"(?:^|\n)\s*(?:password|passwd|secret|api[_\-]?key|token|private[_\-]?key)[\t ]*\n\s*([^\s<]{4,})"#, [.caseInsensitive, .anchorsMatchLines]),
        (#"-----BEGIN\s[\w\s]*PRIVATE KEY-----[\s\S]*?-----END\s[\w\s]*PRIVATE KEY-----"#, []),
        (#"\b[0-9a-f]{32,}\b"#, [.caseInsensitive]),
        (#"\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b"#, []),
        (#"\b(?:10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])|192\.168)\.\d{1,3}\.\d{1,3}(?::\d+)?\b"#, []),
    ].map { try! NSRegularExpression(pattern: $0.0, options: $0.1) }

    static func isSensitive(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}

/// Blurs the view while Sensitive Blur is on; click to reveal (web .censored-item.revealed).
private struct Censored: ViewModifier {
    let active: Bool
    /// Scanned only while the blur is on, so streaming text costs nothing otherwise.
    var text: String?
    @AppStorage(UIVisibility.blurKey) private var pref = "off"
    @State private var revealed = false

    func body(content: Content) -> some View {
        let hide = active && pref == "on" && AppServices.shared.sensitiveFilter && !revealed && (text.map(Censor.isSensitive) ?? true)
        content
            .blur(radius: hide ? 6 : 0)
            .overlay {
                if hide {
                    Color.clear.contentShape(.rect)
                        .onTapGesture { withAnimation(Motion.fast) { revealed = true } }
                        .help("Sensitive content: click to reveal")
                        .accessibilityLabel("Hidden sensitive content")
                        .accessibilityHint("Reveals it")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .accessibilityHidden(hide)
    }
}

extension View {
    /// Privacy blur for a view that is always private (tokens, keys).
    func censored(_ active: Bool = true) -> some View { modifier(Censored(active: active)) }

    /// Blurs only when `text` matches a sensitive pattern.
    func censored(text: String) -> some View { modifier(Censored(active: true, text: text)) }
}
