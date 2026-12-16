import SwiftUI
import Perception
import TetherCore

/// One line of a carrier-code conversation: what this iPhone sent, or the carrier's answer (or why there is none).
struct UssdLine: Identifiable, Equatable {
    let id = UUID()
    let fromMe: Bool
    let text: String
    var failed = false

    /// Persian / Arabic text lays out right to left, whatever the app language.
    var rightToLeft: Bool { text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) } }

    /// A reply the Android phone accepts into the carrier's menu (protocol §5 `ussd.reply`): digits, *, #, +; 1–40.
    static func isReply(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 40 && s.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "*" || $0 == "#" || $0 == "+") }
    }
}

/// The carrier-code (USSD) conversation, as the phone's own dialog shows it: the code, the carrier's answer and, while the
/// carrier's menu stays open, a field for the choice. Opened from the Keypad (a code like *100#) and Link › Phone tools.
struct UssdSheet: View {
    @Environment(\.appModel) private var model
    @State private var reply = ""
    @State private var showRaw = false
    @FocusState private var focused: Bool

    var body: some View { WithPerceptionTracking { bodyContent } }

    private var bodyContent: some View {
        NavigationStack {
            WithPerceptionTracking {
                ScrollViewReader { proxy in
                WithPerceptionTracking {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            let detectedCarrier = model.status.flatMap { IranCarrier.detect(from: $0.sims.map(\.carrier)) }
                            ForEach(model.ussdLines) { line in
                                if !line.fromMe, !line.failed, !showRaw,
                                   let summary = IranUssdParser.parse(line.text, carrier: detectedCarrier),
                                   summary.shouldDisplayCard {
                                    UssdSummaryCard(summary: summary)
                                        .accessibilityIdentifier("ussd.answer")
                                        .id(line.id)
                                } else {
                                    HStack {
                                        if line.fromMe { Spacer(minLength: 60) }
                                        // As the text bubbles: green with white text for what this iPhone sent, grey for the carrier;
                                        // a Persian menu lays out right to left.
                                        Text(line.text)
                                            .font(line.fromMe ? .body.monospaced() : .body)
                                            .foregroundStyle(line.failed ? Color.red : line.fromMe ? Color.white : Color.primary)
                                            .multilineTextAlignment(.leading)
                                            .textSelection(.enabled)
                                            .padding(.horizontal, 13).padding(.vertical, 8)
                                            .background(line.fromMe ? Color.green : Color(.systemGray5),
                                                        in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                                            .environment(\.layoutDirection, line.fromMe ? .leftToRight : (line.rightToLeft ? .rightToLeft : .leftToRight))
                                            .accessibilityIdentifier(line.fromMe ? "ussd.sent" : "ussd.answer")
                                        if !line.fromMe { Spacer(minLength: 40) }
                                    }
                                    .id(line.id)
                                }
                            }
                            if model.ussdPending {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Waiting for the carrier…").foregroundStyle(.secondary)
                                }
                                .accessibilityIdentifier("ussd.waiting")
                            }
                        }
                        .padding()
                    }
                    .onChangeCompat(of: model.ussdLines.count) { _ in
                        if let last = model.ussdLines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                        if model.ussdSessionOpen { focused = true }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                WithPerceptionTracking {
                    if model.ussdSessionOpen {
                        HStack(spacing: 8) {
                            TextField("Your choice", text: $reply)
                                .keyboardType(.phonePad)
                                .font(.body.monospaced())
                                .focused($focused)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                                .environment(\.layoutDirection, .leftToRight)
                                .accessibilityIdentifier("ussd.reply")
                            Button {
                                model.replyUssd(reply); reply = ""
                            } label: {
                                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                                    .accessibilityLabel(Text("Send"))
                            }
                            .disabled(!UssdLine.isReply(reply.trimmingCharacters(in: .whitespaces)) || model.ussdPending || !model.linkState.isConnected)
                            .accessibilityIdentifier("ussd.send")
                        }
                        .padding(.horizontal).padding(.vertical, 8)
                        .background(.bar)
                    }
                }
            }
            .navigationTitle("Carrier code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    WithPerceptionTracking {
                        let detectedCarrier = model.status.flatMap { IranCarrier.detect(from: $0.sims.map(\.carrier)) }
                        let hasCard = model.ussdLines.contains {
                            !$0.fromMe && !$0.failed && (IranUssdParser.parse($0.text, carrier: detectedCarrier)?.shouldDisplayCard == true)
                        }
                        if hasCard {
                            Button(showRaw ? LocalizedStringKey("Summary") : LocalizedStringKey("Raw")) { showRaw.toggle() }
                                .font(.subheadline)
                        }
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    WithPerceptionTracking {
                        if model.ussdSessionOpen {
                            Button("Cancel") { model.cancelUssd() }.accessibilityIdentifier("ussd.cancel")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.closeUssd() }.accessibilityIdentifier("ussd.done")
                }
            }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension IranCarrier {
    var titleKey: LocalizedStringKey {
        switch self {
        case .mci: return "Hamrah-e Aval"
        case .irancell: return "Irancell"
        case .rightel: return "Rightel"
        }
    }
}

extension UssdSummary {
    /// Only replace raw carrier text with the structured card for Iranian carriers, IRR/IRT amounts, or Persian/Arabic text.
    var shouldDisplayCard: Bool {
        if carrier != nil { return true }
        if items.contains(where: { $0.value.hasSuffix(" IRR") || $0.value.hasSuffix(" IRT") }) { return true }
        return raw.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }
    }
}

struct UssdSummaryCard: View {
    let summary: UssdSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let carrier = summary.carrier {
                Text(carrier.titleKey)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color("AccentColor"))
            }
            ForEach(summary.items) { item in
                HStack(spacing: 12) {
                    Text(LocalizedStringKey(item.labelKey))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(item.value)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .environment(\.layoutDirection, item.isLtrValue ? .leftToRight : .rightToLeft)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
