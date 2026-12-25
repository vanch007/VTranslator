import SwiftUI

public struct NearbyConversationPairingView: View {
    @ObservedObject private var service: NearbyConversationService
    @ObservedObject private var settings: AppSettings
    @State private var confirmForget = false

    public init(service: NearbyConversationService, settings: AppSettings) {
        self.service = service
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: statusSymbol)
                    .font(.title3)
                    .foregroundStyle(statusColor)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.headline)
                    Text(statusDetail)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                }
                Spacer()
            }

            if !isConnected {
                pairingControls
            }

            if service.preferredDevice != nil {
                HStack {
                    Button("Reconnect") { service.reconnect() }
                        .buttonStyle(.bordered)
                    Button("Forget Device", role: .destructive) { confirmForget = true }
                        .buttonStyle(.bordered)
                }
                .font(.callout.weight(.semibold))
            }
        }
        .confirmationDialog("Forget this device?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Device", role: .destructive) { service.forgetPreferredDevice() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("VTranslator will stop reconnecting automatically. You can find and connect this device again later.")
        }
        .accessibilityElement(children: .contain)
    }

    private var isConnected: Bool {
        if case .connected = service.state { return true }
        return false
    }

    private var statusTitle: String {
        let zh = settings.snapshot.appLanguageCode == "zh"
        switch service.state {
        case .unsupported:
            return zh ? "附近连接不可用" : "Nearby connection unavailable"
        case .disconnected:
            return service.preferredDevice == nil
                ? (zh ? "连接两台设备" : "Connect two devices")
                : (zh ? "尚未连接设备" : "Not connected")
        case .discovering:
            return service.role == .publisher
                ? (zh ? "等待对方设备加入…" : "Waiting for another device…")
                : (zh ? "正在查找附近设备…" : "Looking for nearby devices…")
        case .awaitingConfirmation:
            return zh ? "请在双方设备确认配对" : "Confirm on both devices"
        case .connecting:
            return zh ? "正在连接…" : "Connecting…"
        case .connected(let peer):
            return zh ? "已连接到 \(peer.displayName)" : "Connected to \(peer.displayName)"
        case .reconnecting(let device, _):
            return zh ? "正在重新连接 \(device.name)…" : "Reconnecting to \(device.name)…"
        case .failed:
            return zh ? "连接异常" : "Connection needs attention"
        }
    }

    private var statusDetail: String {
        if let error = service.lastError { return error.message }
        if case .connected(let peer) = service.state {
            let peerLanguage = LanguageCatalog.language(for: peer.localLanguage, includeLowQuality: true)
            return "\(settings.primaryLanguage.name) ⇄ \(peerLanguage.name) · nearby and private"
        }
        if service.preferredDevice == nil {
            return "Create on one device and find it on the other. The language pair is detected after connection."
        }
        return "Your language: \(settings.primaryLanguage.name) · the other device language is detected when connected"
    }

    private var statusSymbol: String {
        switch service.state {
        case .connected: return "checkmark.circle.fill"
        case .failed, .unsupported: return "exclamationmark.triangle.fill"
        case .discovering, .connecting, .reconnecting: return "antenna.radiowaves.left.and.right"
        default: return "iphone.gen3.radiowaves.left.and.right"
        }
    }

    private var statusColor: Color {
        switch service.state {
        case .connected: return RTTheme.success
        case .failed, .unsupported: return RTTheme.danger
        default: return RTTheme.accent
        }
    }

    private var pairingControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { service.startHosting() } label: {
                    pairingLabel(settings.snapshot.appLanguageCode == "zh" ? "发起对话" : "Host", systemImage: "dot.radiowaves.left.and.right")
                }
                Button { service.startScanning() } label: {
                    pairingLabel(settings.snapshot.appLanguageCode == "zh" ? "加入对话" : "Join", systemImage: "magnifyingglass")
                }
            }

            if service.state == .discovering || service.state == .connecting || service.state == .awaitingConfirmation {
                Button {
                    service.stop()
                } label: {
                    Label(settings.snapshot.appLanguageCode == "zh" ? "停止查找" : "Cancel", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }

            if service.role == .subscriber, !service.pairedDevices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(service.pairedDevices) { device in
                        Button { service.connect(to: device) } label: {
                            HStack {
                                Image(systemName: "iphone.gen3")
                                Text(device.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RTTheme.secondaryText)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.horizontal, 12)
                            .background(RTTheme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Connect to \(device.name)")
                    }
                }
            }
        }
    }

    private func pairingLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(RTTheme.accent)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
