import Foundation

/// Mono Opus decoder wrapping vendored libopus (`COpus`, read-only via bridging header) with reusable decode scratch buffer.
public final class HostOpusDecoder {
    public let rate: Int
    private var state: OpaquePointer?
    public private(set) var lastFrameSamples: Int
    private var decodeScratch: [Int16]

    public init?(rate: Int = 16000) {
        guard [8000, 12000, 16000, 24000, 48000].contains(rate) else { return nil }
        var err: Int32 = 0
        guard let st = opus_decoder_create(Int32(rate), 1, &err), err == OPUS_OK else { return nil }
        state = st
        self.rate = rate
        lastFrameSamples = rate / 50
        decodeScratch = [Int16](repeating: 0, count: rate * 120 / 1000)
    }

    deinit {
        if let state = state { opus_decoder_destroy(state) }
    }

    public func decode(_ packet: Data) -> [Int16] {
        guard let state = state, !packet.isEmpty else { return [] }
        let maxSamples = rate * 120 / 1000
        if decodeScratch.count < maxSamples {
            decodeScratch = [Int16](repeating: 0, count: maxSamples)
        }
        let n = packet.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return opus_decode(state, base, Int32(packet.count), &decodeScratch, Int32(maxSamples), 0)
        }
        guard n > 0 else { return [] }
        lastFrameSamples = Int(n)
        return Array(decodeScratch[0..<Int(n)])
    }

    public func conceal(samples: Int) -> [Int16] {
        guard let state = state, samples > 0 else { return [] }
        if decodeScratch.count < samples {
            decodeScratch = [Int16](repeating: 0, count: samples)
        }
        let n = opus_decode(state, nil, 0, &decodeScratch, Int32(samples), 0)
        guard n > 0 else { return [] }
        return Array(decodeScratch[0..<Int(n)])
    }
}

/// Mono Opus VOIP encoder wrapping vendored libopus (`COpus`) with reusable encode scratch buffer.
public final class HostOpusEncoder {
    public let rate: Int
    private var state: OpaquePointer?
    private var encodeScratch = [UInt8](repeating: 0, count: 1500)

    public init?(rate: Int = 16000, bitrate: Int = 32000, complexity: Int = 3) {
        guard [8000, 12000, 16000, 24000, 48000].contains(rate) else { return nil }
        var err: Int32 = 0
        guard let st = opus_encoder_create(Int32(rate), 1, OPUS_APPLICATION_VOIP, &err), err == OPUS_OK else { return nil }
        state = st
        self.rate = rate
        _ = copus_encoder_set_bitrate(st, Int32(bitrate))
        _ = copus_encoder_set_complexity(st, Int32(min(max(complexity, 0), 10)))
        _ = copus_encoder_set_signal_voice(st)
    }

    deinit {
        if let state = state { opus_encoder_destroy(state) }
    }

    public func encode(_ pcm: [Int16]) -> Data {
        guard let state = state, !pcm.isEmpty else { return Data() }
        let n = opus_encode(state, pcm, Int32(pcm.count), &encodeScratch, Int32(encodeScratch.count))
        guard n > 0 else { return Data() }
        return encodeScratch.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return Data() }
            return Data(bytes: base, count: Int(n))
        }
    }
}
