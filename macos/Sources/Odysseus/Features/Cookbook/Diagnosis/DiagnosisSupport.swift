import AppKit
import OdysseusKit
import SwiftUI

// Small pieces shared by the diagnosis, schedule and dependency screens.
// Candidates for promotion: DiagFlowLayout (wrapping chips), DiagTag (web .cookbook-dep-tag).

enum DiagPasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Wraps children onto new lines (web: `flex-wrap: wrap`).
struct DiagFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !current.items.isEmpty, current.width + spacing + size.width > width {
                rows.append(current)
                current = ([], 0, 0)
            }
            current.width += (current.items.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.items.append(i)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// Small pill (web: .cookbook-dep-tag and status chips).
struct DiagTag: View {
    enum Style { case muted, accent, ok }
    @Environment(ThemeStore.self) private var theme
    let text: String
    var style: Style = .muted

    var body: some View {
        let p = theme.palette
        Text(text)
            .font(.ody(9, .semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(style == .accent ? p.accent : p.fg.opacity(style == .ok ? 0.9 : 0.6))
            .background(style == .accent ? p.accent.opacity(0.14) : p.tint(style == .ok ? 12 : 8), in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(style == .accent ? p.accent.opacity(0.4) : p.tint(16)))
    }
}

/// Compact button with a leading symbol (web: .cookbook-diag-btn / .cookbook-dep-install).
struct DiagButton: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String?
    var prominent = false
    var busy = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) }
                else if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
                Text(title).font(.ody(11, prominent ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(prominent ? p.accent : p.fg)
            .background(prominent ? p.accent.opacity(hover ? 0.22 : 0.14) : (hover ? p.accent.opacity(0.1) : p.panel),
                        in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(hover || prominent ? 0.6 : 0.35)))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hover = $0 }
    }
}

/// Monospaced output box (web: .cookbook-diag-output / recipe <pre>).
struct DiagOutputBox: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    var maxHeight: CGFloat = 180
    var copyable = false

    var body: some View {
        let p = theme.palette
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.ody(10))
                .foregroundStyle(p.fg.opacity(0.9))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(8)
                .padding(.trailing, copyable ? 26 : 0)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(p.codeBg, in: .rect(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            if copyable {
                OdyIconButton(symbol: "doc.on.doc", label: "Copy") { DiagPasteboard.copy(text) }.padding(2)
            }
        }
    }
}

/// A command whose output streams in (web: the Running-tab log of a pip task,
/// shown inline here). One per row / card.
@MainActor @Observable
final class DiagCommandRun {
    private(set) var output = ""
    private(set) var exitCode: Int?
    private(set) var running = false
    private(set) var failure: String?
    let title: String

    init(title: String) { self.title = title }

    var status: String {
        if running { return "\(title)…" }
        if let failure { return "\(title) failed: \(failure)" }
        if let exitCode { return exitCode == 0 ? "\(title) completed." : "\(title) failed (exit \(exitCode))." }
        return title
    }
    var succeeded: Bool { !running && failure == nil && exitCode == 0 }

    func stream(_ client: OdysseusClient, _ command: String) async {
        start()
        do {
            for try await line in try await client.diagnosisShellStream(command) {
                switch line {
                case let .output(s): append(s)
                case let .exit(code): exitCode = code
                }
            }
            if exitCode == nil { exitCode = 0 }
        } catch is CancellationError {
        } catch { failure = AppModel.describe(error) }
        running = false
    }

    /// For routes that answer once (`{ok, output, error}`).
    func once(_ work: () async throws -> InstallReply) async {
        start()
        do {
            let reply = try await work()
            append([reply.output, reply.error].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
            exitCode = reply.exitCode ?? (reply.ok ? 0 : 1)
        } catch { failure = AppModel.describe(error) }
        running = false
    }

    private func start() {
        running = true; output = ""; exitCode = nil; failure = nil
    }

    private func append(_ line: String) {
        guard !line.isEmpty else { return }
        output += line + "\n"
        if output.count > 40_000 { output = String(output.suffix(30_000)) }
    }
}

struct DiagRunView: View {
    @Environment(ThemeStore.self) private var theme
    let run: DiagCommandRun

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if run.running { ProgressView().controlSize(.mini) }
                Text(run.status).font(.ody(11, .semibold))
                if let code = run.exitCode, !run.running {
                    Text("Exit code: \(code)").font(.ody(10)).foregroundStyle(theme.palette.muted)
                }
            }
            if !run.output.isEmpty { DiagOutputBox(text: run.output, copyable: true) }
        }
    }
}

extension Date {
    /// The API's `isoformat() + "Z"` timestamps, with or without fractional seconds.
    init?(diagISO s: String?) {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { self = d; return }
        f.formatOptions = [.withInternetDateTime]
        guard let d = f.date(from: s) else { return nil }
        self = d
    }
}
