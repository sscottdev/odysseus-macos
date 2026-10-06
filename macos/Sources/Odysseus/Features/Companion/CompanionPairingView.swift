import AppKit
import CoreImage.CIFilterBuiltins
import OdysseusKit
import SwiftUI

/// Phone companion pairing (companion/routes.py POST /api/companion/pair): mint a
/// chat-scoped token, show it once with a QR of the `{v,host,port,token}` payload,
/// list paired devices (chat-scoped "companion" API tokens) with revoke.
/// Refuses to show a QR the phone couldn't reach when the server only listens on loopback.
struct CompanionPairingView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var lan: LAN = .checking
    @State private var pairing: (info: CompanionPairing, host: String)?
    @State private var devices: [APIToken] = []
    @State private var busy = false
    @State private var error: String?

    enum LAN: Equatable { case checking, loopbackOnly, reachable(String) }

    private var port: Int { model.client.baseURL.port ?? 80 }

    var body: some View {
        let p = theme.palette
        SettingsCard("Phone Companion", subtitle: "Pair the Odysseus phone app over your local network.") {
            OdyButton(busy ? "Pairing…" : "Pair a Device", prominent: true) { Task { await pair() } }
                .disabled(busy || lan == .loopbackOnly || lan == .checking)
        } content: {
            status
            if let error { Text(error).font(.ody(11)).foregroundStyle(.red) }
            if let pairing { code(pairing.info, host: pairing.host) }
            SectionHeader("Paired devices").padding(.top, 4)
            if devices.isEmpty {
                Text("No paired devices.").font(.ody(11)).foregroundStyle(p.muted)
            } else {
                ForEach(devices) { device($0) }
            }
        }
        .task { await refresh() }
    }

    // MARK: LAN status

    @ViewBuilder private var status: some View {
        let p = theme.palette
        switch lan {
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking network access…").font(.ody(11)) }
                .foregroundStyle(p.muted)
        case .loopbackOnly:
            VStack(alignment: .leading, spacing: 4) {
                Label("Only reachable from this Mac", systemImage: "lock.laptopcomputer")
                    .font(.ody(12, .semibold)).foregroundStyle(p.accent)
                Text("The server is listening on 127.0.0.1, so a phone on your network can't connect and a pairing QR would not work. Run the server bound to your LAN (uvicorn --host 0.0.0.0) or set COMPANION_BASE_URL, then check again.")
                    .font(.ody(11)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                OdyButton("Check Again") { Task { await refresh() } }
            }
        case let .reachable(host):
            Label("Reachable on your network at \(host):\(port)", systemImage: "wifi")
                .font(.ody(11)).foregroundStyle(p.muted)
        }
    }

    // MARK: The one-time code

    private func code(_ info: CompanionPairing, host: String) -> some View {
        let p = theme.palette
        let payload = info.payload(host: host)
        return OdyPanel {
            HStack(alignment: .top, spacing: 16) {
                if let qr = Self.qr(payload) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 180, height: 180)
                        .padding(8).background(.white, in: .rect(cornerRadius: 8))
                        .accessibilityLabel("Pairing QR code")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Scan with the Odysseus phone app").font(.ody(12, .semibold))
                    field("Host", host)
                    field("Port", String(info.port))
                    field("Token", info.token)
                    Text("Shown once. Revoke it below at any time (id \(info.tokenId)).")
                        .font(.ody(10)).foregroundStyle(p.muted)
                    HStack {
                        OdyButton("Copy Pairing Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(payload, forType: .string)
                            Toast.show("Pairing link copied", style: .success)
                        }
                        OdyButton("Done") { pairing = nil }
                    }
                }
            }
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted).frame(width: 40, alignment: .leading)
            Text(value).font(.ody(11)).textSelection(.enabled).lineLimit(2)
        }
    }

    private func device(_ t: APIToken) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Image(systemName: "iphone").foregroundStyle(p.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(t.name) · \(t.tokenPrefix)…").font(.ody(11))
                Text(t.lastUsedAt.map { "Last used \(SessionsStore.relative($0)) ago" } ?? "Never used")
                    .font(.ody(10)).foregroundStyle(p.muted)
            }
            Spacer()
            OdyButton("Revoke") { Task { await revoke(t) } }
        }
    }

    // MARK: Actions

    private func refresh() async {
        lan = .checking
        devices = ((try? await model.client.apiTokens()) ?? []).filter { $0.scopes == ["chat"] && $0.name == "companion" }
        var found: String?
        for ip in Self.lanAddresses() where await model.client.reachable(host: ip, port: port) {
            found = ip
            break
        }
        lan = found.map(LAN.reachable) ?? .loopbackOnly
    }

    private func pair() async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            let info = try await model.client.pairCompanion()
            var host: String?
            for h in [info.host] + info.hosts where await model.client.reachable(host: h, port: info.port) {
                host = h
                break
            }
            guard let host else {
                // Don't leave a live credential behind for a QR we refuse to show.
                try? await model.client.deleteAPIToken(id: info.tokenId)
                lan = .loopbackOnly
                return
            }
            pairing = (info, host)
            await refresh()
        } catch { self.error = AppModel.describe(error) }
    }

    private func revoke(_ t: APIToken) async {
        guard confirm("Revoke \(t.tokenPrefix)…?", detail: "The paired device loses access immediately.",
                      button: "Revoke", destructive: true) else { return }
        do {
            try await model.client.deleteAPIToken(id: t.id)
            if pairing?.info.tokenId == t.id { pairing = nil }
            Toast.show("Device revoked", style: .success)
        } catch { self.error = AppModel.describe(error) }
        await refresh()
    }

    // MARK: Helpers

    /// Non-loopback IPv4 addresses of this Mac's interfaces.
    static func lanAddresses() -> [String] {
        var out: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var cur = head
        while let ifa = cur?.pointee {
            defer { cur = ifa.ifa_next }
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(decoding: host.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self))
            }
        }
        return out
    }

    /// CoreImage QR, unscaled; the view scales it with nearest-neighbour.
    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: ci.extent.width, height: ci.extent.height))
    }
}
