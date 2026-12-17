# iOS SIM Host (`TetherHost`)

`ios-host/` provides a standalone, non-jailbroken iOS SIM-host app (**TetherHost**) so a spare iPhone can act as the SIM holder over the exact same [`PROTOCOL.md`](../protocol/PROTOCOL.md) v1 Bluetooth LE link as the Android SIM phone.

## Compatibility & Building

- **Supported hardware & OS:** Genuine `arm64` `iOS 12.0` through `iOS 27.x` (from iPhone 6 / iOS 12.5.8 through current iPhones), built with pure UIKit + GCD (zero SwiftUI, zero private APIs, zero App Groups).
- **Crypto:** Uses `CryptoKit` on iOS 13+ (`HKDF` on iOS 14+) with a complete iOS 12 `LegacyCrypto` fallback (`Security.framework` `SecKey` + `CommonCrypto` + 4-bit Shoup table-driven GHASH AES-256-GCM).
- **Free Apple ID compatible:** Choose the 1-App-ID `TetherHost-SingleID` scheme (app only) or full `TetherHost` (includes `TetherHostShare` Share Extension).
- **Building genuine `minos 12.0` binaries:**
  ```bash
  ios-host/scripts/build-ios12.sh --config release --variant single --unsigned
  ios-host/scripts/build-ios12.sh --config release --variant full --unsigned
  ```
- **Language:** Starts in 100% English by default regardless of system locale, with a 1-tap persisted **English / فارسی (`EN` / `FA`)** switcher on the Host tab.

## Transports & Telemetry

- **BLE Peripheral:** `CBPeripheralManager` with insecure L2CAP CoC PSM + GATT fallback + Wake characteristic, `tether://pair?c=...` (1.2+) and legacy `tether1:` QR codes.
- **Dual-SIM telemetry (`x.tether.telemetry/1`):** Reports pSIM, eSIM, Dual eSIM, and Dual pSIM radio types (`2G`/`E`/`3G`/`LTE`/`5G`), battery/charging, hotspot, and VPN status, with user-editable SIM 1/2 carrier labels for iOS 16.4+ masked `CTCarrier`.
- **Fast local bulk transfer (`x.tether.lan/1`):** Ephemeral RFC1918/link-local TCP listener (`en*`/`bridge*`/`ap*`, excluding cellular `pdp_ip*` and VPN `utun*`), 30 s idle auto-close, and instant lossless BLE fallback.

## Zero-Jailbreak iMessage & SMS Bridge

Because non-jailbroken iOS prevents apps from reading incoming SMS directly, TetherHost ships an OS-aware **Shortcuts** setup wizard (`iOS 15` | `iOS 17+` toggle) supporting both inbound and outbound bridging:

### iOS 15 (and iOS 12–16) Setup

1. **Inbound Automation (Single-Space Trigger Trick):**
   - Open **Shortcuts › Automation › + › Create Personal Automation › Message**.
   - Set **Message Contains** to `" "` (a single space). On iOS 15, Apple shows a notification banner; tapping it forwards the message immediately.
2. **Sender-Preserving Clipboard Actions:**
   - Add **Text** with 3 lines:
     ```text
     TETHER_INBOUND_V1
     <Shortcut Input → Sender>
     <Shortcut Input → Content>
     ```
   - Add **Copy to Clipboard**, then **Open URLs** → `tetherhost://ingest-clipboard`.
   - TetherHost also accepts implicit `From:`/phone/email headers, JSON (`{"sender":"...","body":"...","isIMessage":true}`), and raw manual copies from Apple Messages via **1-Tap Forward Clipboard**, with a 60-second 64-bit FNV-1a deduplicator and automatic clipboard cleanup for marked payloads.
3. **Hands-Free Outbound `TetherSend` Shortcut (4 Actions):**
   - Create a Shortcut named **`TetherSend`**:
     1. **Get Clipboard**
     2. **Split Text** by **New Lines** (Line 2 = Recipient, Lines 3+ = Body; Line 1 is `TETHER_OUTBOUND_V1`)
     3. **Send Message** (*Show When Run* = **OFF**)
     4. **Open URLs** → `tetherhost://resume?status=sent`
   - When **Auto-Send via `TetherSend` Shortcut** is enabled and TetherHost is foregrounded (including in OLED **Proximity Pocket Awake Mode**), outbound `sms.send` requests automatically launch `shortcuts://run-shortcut?name=TetherSend&input=clipboard` and return to TetherHost (re-engaging Pocket Awake Mode automatically). Use **Test TetherSend** once beforehand to approve iOS 15's one-time Shortcut privacy prompt. If disabled or locked, TetherHost falls back to `MFMessageComposeViewController` or queued status.

### iOS 17+ Setup

- Create a **Message** automation with **Run Immediately** (*Ask Before Running* = **OFF**).
- Pick TetherHost's built-in **Ingest Incoming Message** `AppIntent` (zero App Groups) or use `tetherhost://ingest-clipboard`.
- Pair with the same 4-action **`TetherSend`** Shortcut above for hands-free replies.

## Calls, Contacts & USSD

- **Calls:** Two-way BLE VoIP audio (`libopus 1.5.2` read-only via `COpus` + G.711 µ-law + `AVAudioEngine`) and read-only cellular call state reporting via `CXCallObserver`.
- **Contacts:** Two-way sync via `CNContactStore`.
- **USSD:** Non-jailbroken iOS blocks background USSD; `ussd.send` copies the validated code to the host clipboard and returns a localized explanation so the user can paste it in the Phone keypad.

## Related Docs

- [Architecture](ARCHITECTURE.md)
- [Protocol specification](../protocol/PROTOCOL.md)
- [Persian guide](fa/README.md)
