import AVFoundation
import Foundation

/// Bidirectional 16 kHz mono 20 ms VoIP audio engine (Opus + G.711 u-law) and Find-My-Phone alert tone (iOS 12–27).
public final class HostAudioEngine {
    public var onEncodedFrame: ((HostAudioFrame) -> Void)?
    public var isMuted: Bool = false

    private let queue = DispatchQueue(label: "app.tether.host.audio")
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var encoder: HostOpusEncoder?
    private var decoder: HostOpusDecoder?
    private var codec: HostAudioFrame.Codec = .opus
    private var txSeq: UInt16 = 0
    private var pcmAccum: [Int16] = []
    private var running = false
    private var playerAttached = false

    // Find-My-Phone alarm player
    private var alarmPlayer: AVAudioPlayer?
    private var alarmStopWork: DispatchWorkItem?
    public private(set) var isFindingPhone: Bool = false

    public init() {}

    public func startCallAudio(codec: HostAudioFrame.Codec = .opus, bitrate: Int = 32000) {
        queue.async { [weak self] in
            guard let self = self, !self.running else { return }
            self.codec = codec
            self.txSeq = 0
            self.pcmAccum.removeAll()
            let rate = (codec == .opus) ? 16000 : 8000
            self.encoder = (codec == .opus) ? HostOpusEncoder(rate: rate, bitrate: bitrate, complexity: 3) : nil
            self.decoder = (codec == .opus) ? HostOpusDecoder(rate: rate) : nil

            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
            try? session.setPreferredSampleRate(Double(rate))
            try? session.setPreferredIOBufferDuration(0.020)
            try? session.setActive(true)

            guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true) else {
                return
            }

            if !self.playerAttached {
                self.engine.attach(self.playerNode)
                self.engine.connect(self.playerNode, to: self.engine.mainMixerNode, format: targetFormat)
                self.playerAttached = true
            }

            let input = self.engine.inputNode
            let hwFormat = input.outputFormat(forBus: 0)
            let converter = AVAudioConverter(from: hwFormat, to: targetFormat)
            let frameSamples = rate / 50 // 20 ms

            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
                guard let self = self, let converter = converter else { return }
                let ratio = targetFormat.sampleRate / max(1.0, hwFormat.sampleRate)
                let outCap = AVAudioFrameCount(max(Double(frameSamples), Double(buffer.frameLength) * ratio + 32))
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return }
                var consumed = false
                var err: NSError?
                converter.convert(to: outBuf, error: &err) { _, outStatus in
                    if consumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                guard err == nil, let ch = outBuf.int16ChannelData else { return }
                let count = Int(outBuf.frameLength)
                let ptr = ch[0]
                let samples: [Int16] = self.isMuted
                    ? [Int16](repeating: 0, count: count)
                    : Array(UnsafeBufferPointer(start: ptr, count: count))
                self.queue.async {
                    self.ingestCapturedPCM(samples, frameSamples: frameSamples)
                }
            }

            do {
                try self.engine.start()
                self.playerNode.play()
                self.running = true
            } catch {
                self.running = false
            }
        }
    }

    private func ingestCapturedPCM(_ samples: [Int16], frameSamples: Int) {
        guard running else { return }
        pcmAccum.append(contentsOf: samples)
        while pcmAccum.count >= frameSamples {
            let chunk = Array(pcmAccum.prefix(frameSamples))
            pcmAccum.removeFirst(frameSamples)
            let payload: Data
            if codec == .opus, let enc = encoder {
                payload = enc.encode(chunk)
            } else {
                payload = HostG711.encode(chunk)
            }
            guard !payload.isEmpty else { continue }
            let frame = HostAudioFrame(codec: codec, seq: txSeq, payload: payload)
            txSeq &+= 1
            onEncodedFrame?(frame)
        }
    }

    public func playIncomingFrame(_ frame: HostAudioFrame) {
        queue.async {
            guard self.running else { return }
            let samples: [Int16]
            let rate: Double
            switch frame.codec {
            case .opus:
                rate = 16000
                samples = self.decoder?.decode(frame.payload) ?? []
            case .pcmu:
                rate = 8000
                samples = HostG711.decode(frame.payload)
            }
            guard !samples.isEmpty,
                  let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)),
                  let dst = buf.int16ChannelData?[0] else { return }
            buf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: samples.count)
                }
            }
            self.playerNode.scheduleBuffer(buf, completionHandler: nil)
        }
    }

    public func stopCallAudio() {
        queue.async {
            guard self.running else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.playerNode.stop()
            self.engine.stop()
            self.pcmAccum.removeAll()
            self.encoder = nil
            self.decoder = nil
            self.running = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Find My Phone Alert Tone (30 s max)

    public func setFindPhone(on: Bool, onAutoStop: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.alarmStopWork?.cancel()
            self.alarmStopWork = nil
            if !on {
                self.alarmPlayer?.stop()
                self.alarmPlayer = nil
                self.isFindingPhone = false
                return
            }

            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)

            let wav = Self.synthesizeAlertWav(durationSeconds: 1.0, frequencyHz: 880.0)
            if let player = try? AVAudioPlayer(data: wav) {
                player.numberOfLoops = -1
                player.volume = 1.0
                player.play()
                self.alarmPlayer = player
                self.isFindingPhone = true

                let stopWork = DispatchWorkItem { [weak self] in
                    self?.alarmPlayer?.stop()
                    self?.alarmPlayer = nil
                    self?.isFindingPhone = false
                    onAutoStop?()
                }
                self.alarmStopWork = stopWork
                self.queue.asyncAfter(deadline: .now() + 30.0, execute: stopWork)
            }
        }
    }

    private static func synthesizeAlertWav(durationSeconds: Double, frequencyHz: Double) -> Data {
        let sampleRate = 16000
        let count = Int(Double(sampleRate) * durationSeconds)
        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            // Beep-beep cadence: 0..0.2s and 0.3..0.5s
            let active = (t < 0.2) || (t >= 0.3 && t < 0.5)
            let amp: Double = active ? 24000.0 : 0.0
            let sample = Int16(amp * sin(2.0 * Double.pi * frequencyHz * t))
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }

        // Standard 44-byte WAV header
        var wav = Data(capacity: 44 + pcm.count)
        let dataSize = UInt32(pcm.count)
        let riffSize = UInt32(36 + pcm.count)
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE32(riffSize)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(1) // mono
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        wav.append(contentsOf: "data".utf8)
        appendLE32(dataSize)
        wav.append(pcm)
        return wav
    }
}
