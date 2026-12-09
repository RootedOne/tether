import Perception
import SwiftUI
import TetherCore

/// Link › Messages › SIM for texts: only with two SIMs in the Android phone. Stored on this iPhone.
struct TextSimSection: View {
    @Environment(\.appModel) private var model
    @AppStorage(TextSim.key) private var stored = TextSim.phoneDefault
    let sims: [SimInfo]

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if sims.count > 1 {
            let labeledSims = sims.map { (sim: $0, label: model.simLabel($0)) }
            Section {
                // A SIM no longer in the Android phone shows (and is used) as the phone's default; it stays stored.
                Picker(selection: Binding(get: { shown }, set: { stored = $0 })) {
                    Text("Phone's default").tag(TextSim.phoneDefault)
                    ForEach(labeledSims, id: \.sim.sub) { entry in
                        Text(entry.label).tag(String(entry.sim.sub))
                    }
                } label: {
                    Label("SIM for texts", systemImage: "simcard.2")
                }
                .accessibilityIdentifier("link.textSim")
                .id("textsim")   // -TetherDemoTextSim scrolls here (screenshots)
            } header: {
                Text("Messages")
            } footer: {
                Text("A new message starts on this SIM. A conversation starts on the SIM its other side last wrote to, so a reply goes out on the SIM the text came in on, or on the SIM you chose in that conversation. Phone's default: the Android phone's default for texts.")
            }
        }
    }

    private var shown: String {
        guard let sub = TextSim.setting(stored: stored), sims.contains(where: { $0.sub == sub }) else { return TextSim.phoneDefault }
        return String(sub)
    }
}
