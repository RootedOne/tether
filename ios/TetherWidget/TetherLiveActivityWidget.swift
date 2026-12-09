import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.1, *)
struct TetherLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TetherActivityAttributes.self) { context in
            LockScreenBannerView(deviceName: context.attributes.deviceName, state: context.state)
                .activityBackgroundTint(.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 4) {
                        SimSignalRow(carrier: s.sim1Carrier, bars: s.sim1Signal, connected: s.connected)
                        if let c2 = s.sim2Carrier, let b2 = s.sim2Signal {
                            SimSignalRow(carrier: c2, bars: b2, connected: s.connected)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 4) {
                        BatteryBadge(pct: s.batteryPct, charging: s.charging, eco: s.ecoActive)
                        HStack(spacing: 4) {
                            if s.hotspotOn {
                                Image(systemName: "personalhotspot")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                            if s.vpnOn {
                                Image(systemName: "network.badge.shield.half.filled")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        if s.helperOffline {
                            Label("Call audio offline (re-arm)", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                        } else if s.ecoActive {
                            Label("BLE survival mode", systemImage: "leaf.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                        } else if !s.connected {
                            Label(s.stale ? String(localized: "Link paused") : String(localized: "Reconnecting…"), systemImage: "antenna.radiowaves.left.and.right.slash")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Label(context.attributes.deviceName, systemImage: "link")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            } compactLeading: {
                if s.helperOffline {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    SignalBarsGlyph(bars: s.connected ? s.sim1Signal : 0)
                }
            } compactTrailing: {
                if let bat = s.batteryPct {
                    HStack(spacing: 2) {
                        if s.charging {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                        Text("\(bat)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(bat <= 15 && !s.charging ? .red : .primary)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                } else {
                    Image(systemName: s.connected ? "link" : "slash.circle")
                        .font(.caption2)
                }
            } minimal: {
                if s.helperOffline {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    SignalBarsGlyph(bars: s.connected ? s.sim1Signal : 0)
                }
            }
        }
    }
}

@available(iOS 16.1, *)
private struct LockScreenBannerView: View {
    let deviceName: String
    let state: TetherActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(state.connected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(deviceName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if state.helperOffline {
                    Label("Audio offline", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else if state.ecoActive {
                    Label("Eco", systemImage: "leaf.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if state.hotspotOn {
                    Image(systemName: "personalhotspot")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if state.vpnOn {
                    Image(systemName: "network.badge.shield.half.filled")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                BatteryBadge(pct: state.batteryPct, charging: state.charging, eco: state.ecoActive)
            }
            HStack(spacing: 16) {
                SimSignalRow(carrier: state.sim1Carrier, bars: state.sim1Signal, connected: state.connected)
                if let c2 = state.sim2Carrier, let b2 = state.sim2Signal {
                    SimSignalRow(carrier: c2, bars: b2, connected: state.connected)
                }
                Spacer()
                if !state.connected {
                    Text(state.stale ? String(localized: "Paused") : String(localized: "Reconnecting…"))
                        .font(.caption2)
                        .foregroundStyle(.gray)
                }
            }
        }
        .padding(14)
    }
}

private struct SimSignalRow: View {
    let carrier: String
    let bars: Int
    let connected: Bool

    var body: some View {
        HStack(spacing: 6) {
            SignalBarsGlyph(bars: connected ? bars : 0)
            Text(carrier.isEmpty ? "SIM" : carrier)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

private struct SignalBarsGlyph: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= bars ? Color.green : Color.gray.opacity(0.45))
                    .frame(width: 2.5, height: CGFloat(3 + i * 2))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct BatteryBadge: View {
    let pct: Int?
    let charging: Bool
    let eco: Bool

    var body: some View {
        if let pct {
            HStack(spacing: 3) {
                Image(systemName: charging ? "battery.100.bolt" : (pct <= 15 ? "battery.25" : "battery.75"))
                    .font(.caption2)
                    .foregroundStyle(charging ? .green : (pct <= 15 || eco ? .orange : .white))
                Text("\(pct)%")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}
