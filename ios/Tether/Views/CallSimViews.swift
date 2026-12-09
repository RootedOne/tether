import Perception
import SwiftUI
import TetherCore

/// Link › Calls › SIM for calls (#81): only with two SIMs in the Android phone. Stored on this iPhone.
struct CallSimSection: View {
    @Environment(\.appModel) private var model
    @AppStorage(CallSimSetting.key) private var stored = CallSimSetting.phoneDefault.stored
    let sims: [SimInfo]

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if sims.count > 1 {
            let labeledSims = sims.map { (sim: $0, label: model.simLabel($0)) }
            Section {
                // A SIM no longer in the Android phone shows (and dials) as the phone's default; it stays stored.
                Picker(selection: Binding(get: { CallSimSetting(stored: stored).effective(sims: sims.map(\.sub)).stored },
                                          set: { stored = $0 })) {
                    Text("Phone's default").tag(CallSimSetting.phoneDefault.stored)
                    ForEach(labeledSims, id: \.sim.sub) { entry in
                        Text(entry.label).tag(CallSimSetting.sim(entry.sim.sub).stored)
                    }
                    Text("Ask every time").tag(CallSimSetting.ask.stored)
                } label: {
                    Label("SIM for calls", systemImage: "simcard.2")
                }
                .accessibilityIdentifier("link.callSim")
                .id("callsim")   // -TetherDemoCallSim scrolls here (screenshots)
            } header: {
                Text("Calls")
            } footer: {
                Text("Calls from Contacts, Favourites, Messages, links and Shortcuts go out on this SIM. The Keypad starts on it, and Recents calls back on the SIM the call used. Phone's default: the SIM chosen in your conversation with that number, else the Android phone's default for calls.")
            }
        }
    }
}

/// "Ask every time": which SIM, before the call starts (RootView). Lists the SIMs by name.
struct CallSimQuestion: ViewModifier {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let req = router.simRequest
            let labeledSims = model.sims.map { (sim: $0, label: model.simLabel($0)) }
            content.confirmationDialog(
                req.map { String(localized: "Call \(model.name(for: $0.number) ?? model.formatted($0.number))") } ?? "",
                isPresented: Binding(get: { req != nil }, set: { if !$0 { router.simRequest = nil } }),
                titleVisibility: .visible, presenting: req
            ) { r in
                ForEach(labeledSims, id: \.sim.sub) { entry in
                    Button(entry.label) { model.dial(r.number, sub: entry.sim.sub) }
                        .accessibilityIdentifier("callSim.\(entry.sim.slot)")
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Choose the SIM for this call.")
            }
        }
    }
}
