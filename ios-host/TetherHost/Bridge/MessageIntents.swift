import Foundation
#if canImport(AppIntents)
import AppIntents

/// iOS 16+ Apple Shortcuts AppIntent for zero-jailbreak incoming SMS/iMessage forwarding into Tether Host.
@available(iOS 16.0, *)
public struct IngestIncomingMessageIntent: AppIntent {
    public static var title: LocalizedStringResource = "Ingest Incoming Message"
    public static var description = IntentDescription("Forwards an incoming SMS or iMessage from Apple Shortcuts Automation into Tether Host.")
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Sender")
    public var sender: String

    @Parameter(title: "Message Body")
    public var body: String

    @Parameter(title: "Is iMessage", default: false)
    public var isIMessage: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let payload = HostIngestPayload(
            from: sender.isEmpty ? "Shortcut" : sender,
            body: body,
            isIMessage: isIMessage
        )
        _ = await MainActor.run {
            AppDelegate.sharedHub.ingestExternalMessage(payload)
        }
        return .result()
    }
}

@available(iOS 16.0, *)
public struct PushTelemetryIntent: AppIntent {
    public static var title: LocalizedStringResource = "Push SIM Telemetry"
    public static var description = IntentDescription("Sends an immediate SIM and battery telemetry update to the paired Tether client.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppDelegate.sharedHub.pushTelemetryNow(urgent: true)
        }
        return .result()
    }
}

@available(iOS 16.0, *)
public struct TetherHostShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: IngestIncomingMessageIntent(),
            phrases: ["Ingest message in \(.applicationName)"],
            shortTitle: "Ingest Message",
            systemImageName: "message.fill"
        )
        AppShortcut(
            intent: PushTelemetryIntent(),
            phrases: ["Push telemetry in \(.applicationName)"],
            shortTitle: "Push Telemetry",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
    }
}
#endif
