import CoreBluetooth
import Foundation

/// Exact BLE UUIDs matching `PROTOCOL.md` §1 and untouched `ios/Tether`.
public enum HostBleUUID {
    public static let service = CBUUID(string: "5ABF5C3C-2BF1-4B1C-9E8E-5D153F835BD5")
    public static let psm = CBUUID(string: "6C0D1EB1-67F4-4181-9752-9CC90D6EFF88")
    public static let rx = CBUUID(string: "214E1CD9-F397-4A0F-BB6C-ED1D8C7A38A5")
    public static let tx = CBUUID(string: "7BA52139-0888-4234-A49D-0271E0F2A647")
    public static let wake = CBUUID(string: "9A3F1C52-7E0B-4D8A-B1E6-2C5D4F7A8E31")
    public static let restoreIdentifier = "app.tether.host.peripheral"
}

/// Priority outbound queue ensuring `call.state` / urgent control and audio frames jump ahead of bulk sync & telemetry.
public final class HostOutboundQueue {
    public enum Priority: Int, Comparable {
        case urgent = 0
        case audio = 1
        case normal = 2
        case bulk = 3

        public static func < (lhs: Priority, rhs: Priority) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public struct Item {
        public let priority: Priority
        public let data: Data
        public let label: String
        public let createdAt: Date

        public init(priority: Priority, data: Data, label: String = "", createdAt: Date = Date()) {
            self.priority = priority
            self.data = data
            self.label = label
            self.createdAt = createdAt
        }
    }

    private var buckets: [[Item]] = [[], [], [], []]
    private var bucketHeads: [Int] = [0, 0, 0, 0]
    private let lock = NSLock()

    public init() {}

    public func enqueue(_ item: Item) {
        lock.lock()
        buckets[item.priority.rawValue].append(item)
        lock.unlock()
    }

    public func dequeue() -> Item? {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<buckets.count {
            let head = bucketHeads[i]
            if head < buckets[i].count {
                let item = buckets[i][head]
                let nextHead = head + 1
                if nextHead == buckets[i].count {
                    buckets[i].removeAll(keepingCapacity: true)
                    bucketHeads[i] = 0
                } else if nextHead >= 32 {
                    buckets[i].removeFirst(nextHead)
                    bucketHeads[i] = 0
                } else {
                    bucketHeads[i] = nextHead
                }
                return item
            }
        }
        return nil
    }

    public func dropStaleAudio(olderThan seconds: TimeInterval = 0.060, now: Date = Date()) {
        lock.lock()
        let idx = Priority.audio.rawValue
        let head = bucketHeads[idx]
        if head > 0 {
            buckets[idx].removeFirst(head)
            bucketHeads[idx] = 0
        }
        buckets[idx].removeAll { now.timeIntervalSince($0.createdAt) > seconds }
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        for i in 0..<buckets.count {
            buckets[i].removeAll()
            bucketHeads[i] = 0
        }
        lock.unlock()
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        var total = 0
        for i in 0..<buckets.count {
            total += max(0, buckets[i].count - bucketHeads[i])
        }
        return total
    }
}

public protocol HostBlePeripheralDelegate: AnyObject {
    func peripheral(_ peripheral: HostBlePeripheral, didChangeState state: HostBlePeripheral.State)
    func peripheral(_ peripheral: HostBlePeripheral, didEstablishSession centralKey: Data, transport: String)
    func peripheral(_ peripheral: HostBlePeripheral, didReceiveControl data: Data, centralKey: Data, transport: String)
    func peripheral(_ peripheral: HostBlePeripheral, didReceiveAudio frame: HostAudioFrame, centralKey: Data)
    func peripheral(_ peripheral: HostBlePeripheral, didDisconnect reason: String)
}

/// CoreBluetooth BLE Peripheral + insecure L2CAP CoC + GATT fallback implementing `PROTOCOL.md` §1–§4.
public final class HostBlePeripheral: NSObject {
    public enum State: Equatable {
        case unknown
        case poweredOff
        case unauthorized
        case idle
        case advertising(psm: UInt16)
        case connected(transport: String)
    }

    public weak var delegate: HostBlePeripheralDelegate?
    public let queue: DispatchQueue
    public private(set) var state: State = .unknown {
        didSet {
            if state != oldValue {
                delegate?.peripheral(self, didChangeState: state)
            }
        }
    }

    private let identity: HostIdentity
    private var manager: CBPeripheralManager?
    private var service: CBMutableService?
    private var psmChar: CBMutableCharacteristic?
    private var rxChar: CBMutableCharacteristic?
    private var txChar: CBMutableCharacteristic?
    private var wakeChar: CBMutableCharacteristic?

    private var publishedPSM: CBL2CAPPSM = 0
    private var shouldAdvertise = false
    private var subscribedTXCentrals: [CBCentral] = []
    private var subscribedWakeCentrals: [CBCentral] = []

    // Active link state
    private var l2capChannel: CBL2CAPChannel?
    private var l2capOutBuffer = Data()
    private var gattOutBuffer = Data()
    private var activeTransport: String = "none"
    private var reader = HostRecordReader()
    private var handshake: HostPeripheralHandshake?
    private var session: HostSecureSession?
    private var activeCentralKey: Data?
    private let outboundQueue = HostOutboundQueue()
    private var l2capReadScratch = [UInt8](repeating: 0, count: 4096)
    private var streamRunLoopThread: Thread?

    public init(identity: HostIdentity, queue: DispatchQueue = DispatchQueue(label: "app.tether.host.ble")) {
        self.identity = identity
        self.queue = queue
        super.init()
    }

    /// Pure factory for the GATT service & all 4 characteristics (zero encrypted permissions, little-endian uint16 PSM).
    public static func makeService(psm: UInt16) -> (service: CBMutableService,
                                                    psmChar: CBMutableCharacteristic,
                                                    rxChar: CBMutableCharacteristic,
                                                    txChar: CBMutableCharacteristic,
                                                    wakeChar: CBMutableCharacteristic) {
        var psmData = Data(capacity: 2)
        psmData.appendLE(psm)

        let psmChar = CBMutableCharacteristic(
            type: HostBleUUID.psm,
            properties: [.read],
            value: psm == 0 ? nil : psmData,
            permissions: [.readable]
        )
        let rxChar = CBMutableCharacteristic(
            type: HostBleUUID.rx,
            properties: [.writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let txChar = CBMutableCharacteristic(
            type: HostBleUUID.tx,
            properties: [.notify],
            value: nil,
            permissions: []
        )
        let wakeChar = CBMutableCharacteristic(
            type: HostBleUUID.wake,
            properties: [.notify],
            value: nil,
            permissions: []
        )

        let svc = CBMutableService(type: HostBleUUID.service, primary: true)
        svc.characteristics = [psmChar, rxChar, txChar, wakeChar]
        return (svc, psmChar, rxChar, txChar, wakeChar)
    }

    public func startAdvertising() {
        queue.async {
            self.shouldAdvertise = true
            if self.manager == nil {
                let opts: [String: Any] = [
                    CBPeripheralManagerOptionRestoreIdentifierKey: HostBleUUID.restoreIdentifier,
                    CBPeripheralManagerOptionShowPowerAlertKey: true
                ]
                self.manager = CBPeripheralManager(delegate: self, queue: self.queue, options: opts)
            } else {
                self.setupServiceAndAdvertiseIfReady()
            }
        }
    }

    public func stopAdvertising() {
        queue.async {
            self.shouldAdvertise = false
            self.manager?.stopAdvertising()
            if case .advertising = self.state {
                self.state = .idle
            }
        }
    }

    public func disconnectSession(reason: String = "reset") {
        queue.async {
            self.teardownActiveLink(reason: reason)
        }
    }

    public func sendWakeNotification() {
        queue.async {
            guard let mgr = self.manager, let wakeChar = self.wakeChar, !self.subscribedWakeCentrals.isEmpty else { return }
            _ = mgr.updateValue(Data([0x01]), for: wakeChar, onSubscribedCentrals: nil)
        }
    }

    public func sendControl(_ jsonData: Data, priority: HostOutboundQueue.Priority = .normal, wakeFirst: Bool = false) {
        queue.async {
            guard let session = self.session else { return }
            if wakeFirst {
                if let mgr = self.manager, let wakeChar = self.wakeChar, !self.subscribedWakeCentrals.isEmpty {
                    _ = mgr.updateValue(Data([0x01]), for: wakeChar, onSubscribedCentrals: nil)
                }
            }
            guard let wire = try? session.sealEncoded(channel: HostProto.channelControl, jsonData) else { return }
            self.outboundQueue.enqueue(HostOutboundQueue.Item(priority: priority, data: wire, label: "ctrl"))
            self.pumpOutbound()
        }
    }

    public func sendAudio(_ frame: HostAudioFrame) {
        queue.async {
            guard let session = self.session else { return }
            self.outboundQueue.dropStaleAudio(olderThan: 0.060)
            guard let wire = try? session.sealEncoded(channel: HostProto.channelAudio, frame.encoded()) else { return }
            self.outboundQueue.enqueue(HostOutboundQueue.Item(priority: .audio, data: wire, label: "audio"))
            self.pumpOutbound()
        }
    }

    // MARK: - Internal BLE Setup

    private func setupServiceAndAdvertiseIfReady() {
        guard let mgr = manager else { return }
        switch mgr.state {
        case .poweredOn:
            break
        case .poweredOff:
            state = .poweredOff
            return
        case .unauthorized:
            state = .unauthorized
            return
        default:
            return
        }

        if service == nil {
            if publishedPSM == 0 {
                // Publish insecure L2CAP channel (protocol §1: NO link-layer encryption)
                mgr.publishL2CAPChannel(withEncryption: false)
            }
            let built = Self.makeService(psm: publishedPSM)
            self.service = built.service
            self.psmChar = built.psmChar
            self.rxChar = built.rxChar
            self.txChar = built.txChar
            self.wakeChar = built.wakeChar
            mgr.removeAllServices()
            mgr.add(built.service)
        }

        if shouldAdvertise && !mgr.isAdvertising {
            // Advertise service UUID ONLY, no local name (protocol §1)
            mgr.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [HostBleUUID.service]])
            if session == nil {
                state = .advertising(psm: publishedPSM)
            }
        }
    }

    private func handleIncomingBytes(_ data: Data, transport: String) {
        if activeTransport == "none" {
            activeTransport = transport
        }
        reader.append(data)
        do {
            let records = try reader.drain()
            for rec in records {
                processRecord(rec, transport: transport)
            }
        } catch {
            teardownActiveLink(reason: "framing error")
        }
    }

    private func processRecord(_ record: HostRecord, transport: String) {
        if let activeSession = session, let centralKey = activeCentralKey {
            do {
                let (ch, payload) = try activeSession.open(record)
                switch ch {
                case HostProto.channelControl:
                    delegate?.peripheral(self, didReceiveControl: payload, centralKey: centralKey, transport: transport)
                case HostProto.channelAudio:
                    if let frame = HostAudioFrame.parse(payload) {
                        delegate?.peripheral(self, didReceiveAudio: frame, centralKey: centralKey)
                    }
                default:
                    break
                }
            } catch {
                teardownActiveLink(reason: "sealed record error")
            }
            return
        }

        // Handshake phase
        if record.kind == HostRecordKind.hello.rawValue {
            let hs = HostPeripheralHandshake(staticKey: identity.staticKey())
            do {
                let reply = try hs.receiveHello(
                    record,
                    isPaired: { [weak self] key in self?.identity.isPaired(centralStaticKey: key) ?? false },
                    pairingToken: { [weak self] key in self?.identity.tokenForPairHello(centralStaticKey: key) }
                )
                enqueueRaw(reply.encoded(), priority: .urgent)
                if reply.kind == HostRecordKind.helloAck.rawValue {
                    self.handshake = hs
                } else {
                    self.handshake = nil
                }
            } catch {
                enqueueRaw(HostRecord(.reject, Data([1])).encoded(), priority: .urgent)
                self.handshake = nil
            }
            return
        }

        if let hs = handshake, record.kind == HostRecordKind.sealed.rawValue {
            do {
                let (established, finReply) = try hs.receiveFinish(record)
                enqueueRaw(finReply.encoded(), priority: .urgent)
                guard let hello = hs.hello else {
                    teardownActiveLink(reason: "missing hello")
                    return
                }
                if hello.mode == .pair {
                    identity.completePairing(centralStaticKey: hello.staticKey)
                }
                self.session = established
                self.activeCentralKey = hello.staticKey
                self.handshake = nil
                self.activeTransport = transport
                self.state = .connected(transport: transport)
                delegate?.peripheral(self, didEstablishSession: hello.staticKey, transport: transport)
            } catch {
                enqueueRaw(HostRecord(.reject, Data([3])).encoded(), priority: .urgent)
                teardownActiveLink(reason: "finish failed")
            }
            return
        }

        teardownActiveLink(reason: "unexpected record kind \(record.kind)")
    }

    private func enqueueRaw(_ raw: Data, priority: HostOutboundQueue.Priority) {
        outboundQueue.enqueue(HostOutboundQueue.Item(priority: priority, data: raw, label: "raw"))
        pumpOutbound()
    }

    private func pumpOutbound() {
        if let channel = l2capChannel, let outStream = channel.outputStream {
            while l2capOutBuffer.count < 8192, let next = outboundQueue.dequeue() {
                l2capOutBuffer.append(next.data)
            }
            flushL2CAPOutput(outStream)
            return
        }

        // GATT TX fallback
        guard let mgr = manager, let txChar = txChar, !subscribedTXCentrals.isEmpty else { return }
        while gattOutBuffer.isEmpty, let next = outboundQueue.dequeue() {
            gattOutBuffer.append(next.data)
        }
        flushGATTOutput(mgr: mgr, txChar: txChar)
    }

    private func flushL2CAPOutput(_ stream: OutputStream) {
        while !l2capOutBuffer.isEmpty && stream.hasSpaceAvailable {
            let chunkLen = min(l2capOutBuffer.count, 2048)
            let written = l2capOutBuffer.withUnsafeBytes { raw -> Int in
                guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return stream.write(ptr, maxLength: chunkLen)
            }
            if written > 0 {
                l2capOutBuffer.removeFirst(written)
            } else {
                break
            }
            if l2capOutBuffer.isEmpty, let next = outboundQueue.dequeue() {
                l2capOutBuffer.append(next.data)
            }
        }
    }

    private func flushGATTOutput(mgr: CBPeripheralManager, txChar: CBMutableCharacteristic) {
        let mtu = max(20, subscribedTXCentrals.map { $0.maximumUpdateValueLength }.min() ?? 20)
        while !gattOutBuffer.isEmpty {
            let chunkLen = min(gattOutBuffer.count, mtu)
            let chunk = Data(gattOutBuffer.prefix(chunkLen))
            if mgr.updateValue(chunk, for: txChar, onSubscribedCentrals: nil) {
                gattOutBuffer.removeFirst(chunkLen)
                if gattOutBuffer.isEmpty, let next = outboundQueue.dequeue() {
                    gattOutBuffer.append(next.data)
                }
            } else {
                // Wait for peripheralManagerIsReady(toUpdateSubscribers:)
                break
            }
        }
    }

    private func teardownActiveLink(reason: String) {
        let wasConnected = (session != nil)
        if let ch = l2capChannel {
            ch.inputStream?.delegate = nil
            ch.outputStream?.delegate = nil
            ch.inputStream?.close()
            ch.outputStream?.close()
            l2capChannel = nil
        }
        l2capOutBuffer.removeAll(keepingCapacity: false)
        gattOutBuffer.removeAll(keepingCapacity: false)
        outboundQueue.clear()
        reader.reset()
        handshake = nil
        session = nil
        activeCentralKey = nil
        activeTransport = "none"
        if shouldAdvertise, manager?.state == .poweredOn {
            state = .advertising(psm: publishedPSM)
        } else {
            state = .idle
        }
        if wasConnected {
            delegate?.peripheral(self, didDisconnect: reason)
        }
    }
}

// MARK: - CBPeripheralManagerDelegate

extension HostBlePeripheral: CBPeripheralManagerDelegate {
    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            setupServiceAndAdvertiseIfReady()
        case .poweredOff:
            teardownActiveLink(reason: "bluetooth off")
            state = .poweredOff
        case .unauthorized:
            teardownActiveLink(reason: "unauthorized")
            state = .unauthorized
        default:
            break
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        if let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService],
           let restored = services.first(where: { $0.uuid == HostBleUUID.service }) {
            self.service = restored
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        guard error == nil else { return }
        publishedPSM = PSM
        if case .advertising = state {
            state = .advertising(psm: PSM)
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard error == nil, let channel = channel else { return }
        teardownActiveLink(reason: "new l2cap channel")
        l2capChannel = channel
        activeTransport = "l2cap"
        channel.inputStream?.delegate = self
        channel.outputStream?.delegate = self
        DispatchQueue.main.async {
            channel.inputStream?.schedule(in: .main, forMode: .common)
            channel.outputStream?.schedule(in: .main, forMode: .common)
            channel.inputStream?.open()
            channel.outputStream?.open()
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == HostBleUUID.psm {
            var data = Data(capacity: 2)
            if publishedPSM != 0 {
                data.appendLE(publishedPSM)
            }
            if request.offset <= data.count {
                request.value = data.subdata(in: request.offset..<data.count)
                peripheral.respond(to: request, withResult: .success)
            } else {
                peripheral.respond(to: request, withResult: .invalidOffset)
            }
            return
        }
        peripheral.respond(to: request, withResult: .attributeNotFound)
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for req in requests {
            if req.characteristic.uuid == HostBleUUID.rx, let val = req.value {
                handleIncomingBytes(val, transport: "gatt")
            }
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        if characteristic.uuid == HostBleUUID.tx {
            if !subscribedTXCentrals.contains(where: { $0.identifier == central.identifier }) {
                subscribedTXCentrals.append(central)
            }
            pumpOutbound()
        } else if characteristic.uuid == HostBleUUID.wake {
            if !subscribedWakeCentrals.contains(where: { $0.identifier == central.identifier }) {
                subscribedWakeCentrals.append(central)
            }
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if characteristic.uuid == HostBleUUID.tx {
            subscribedTXCentrals.removeAll { $0.identifier == central.identifier }
            if subscribedTXCentrals.isEmpty && l2capChannel == nil && session != nil {
                teardownActiveLink(reason: "gatt unsubscribed")
            }
        } else if characteristic.uuid == HostBleUUID.wake {
            subscribedWakeCentrals.removeAll { $0.identifier == central.identifier }
        }
    }

    public func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        pumpOutbound()
    }
}

// MARK: - StreamDelegate (L2CAP)

extension HostBlePeripheral: StreamDelegate {
    public func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        queue.async { [weak self] in
            guard let self = self, let ch = self.l2capChannel else { return }
            switch eventCode {
            case .hasBytesAvailable:
                guard let input = aStream as? InputStream else { return }
                while input.hasBytesAvailable {
                    let n = input.read(&self.l2capReadScratch, maxLength: self.l2capReadScratch.count)
                    if n > 0 {
                        if self.activeTransport == "none" {
                            self.activeTransport = "l2cap"
                        }
                        self.l2capReadScratch.withUnsafeBufferPointer { bPtr in
                            self.reader.append(bytes: UnsafeBufferPointer(start: bPtr.baseAddress, count: n))
                        }
                        do {
                            let records = try self.reader.drain()
                            for rec in records {
                                self.processRecord(rec, transport: "l2cap")
                            }
                        } catch {
                            self.teardownActiveLink(reason: "framing error")
                            break
                        }
                    } else {
                        break
                    }
                }
            case .hasSpaceAvailable:
                if let out = ch.outputStream {
                    self.flushL2CAPOutput(out)
                }
            case .endEncountered, .errorOccurred:
                self.teardownActiveLink(reason: "l2cap closed")
            default:
                break
            }
        }
    }
}
