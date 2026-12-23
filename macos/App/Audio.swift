import AVFoundation
import Foundation
import os
import RemoteAudioProtocol

final class SoundcoreAudioSource: @unchecked Sendable {
    private var gain: VoiceInputGain
    private let lock = NSLock()
    private var callback: (@Sendable ([Float]) -> Void)?
    private let converter: AVAudioConverter
    private let compressedFormat: AVAudioFormat
    private let pcmFormat: AVAudioFormat
    private(set) var frames = 0

    init(gain: VoiceInputGain = VoiceInputGain(), onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        var description = AudioStreamBasicDescription(mSampleRate: 16_000, mFormatID: kAudioFormatOpus,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 320, mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let compressed = AVAudioFormat(streamDescription: &description),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                      channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: compressed, to: pcm) else {
            throw SoundcoreProtocol.Failure.decode
        }
        self.gain = gain
        self.compressedFormat = compressed
        self.pcmFormat = pcm
        converter.primeMethod = .none
        // Raw BLE Opus has no container pre-skip. Do not apply the converter's
        // default leading trim to the first microphone packet.
        converter.primeInfo = AVAudioConverterPrimeInfo(leadingFrames: 0, trailingFrames: 0)
        self.converter = converter
        callback = onSamples
    }

    func updateGain(_ value: VoiceInputGain) {
        lock.withLock { gain = value }
    }

    func append(_ decrypted: Data) throws -> Float {
        lock.lock()
        defer { lock.unlock() }
        // The D3200 protocol pads each Opus packet to a fixed 160 bytes.
        var packet = decrypted
        while packet.count > 1 && packet.last == 0 { packet.removeLast() }
        let compressed = AVAudioCompressedBuffer(format: compressedFormat, packetCapacity: 1,
                                                maximumPacketSize: packet.count)
        compressed.packetCount = 1
        compressed.byteLength = UInt32(packet.count)
        packet.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { memcpy(compressed.data, base, packet.count) }
        }
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 320, mDataByteSize: UInt32(packet.count))
        guard let output = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 1920) else {
            throw SoundcoreProtocol.Failure.decode
        }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return compressed
        }
        guard result != .error, let channel = output.floatChannelData?[0] else {
            throw SoundcoreProtocol.Failure.decode
        }
        let decoded = gain.apply(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
        frames += 1
        callback?(decoded)
        return decoded.isEmpty ? 0 : sqrt(decoded.reduce(0) { $0 + $1 * $1 } / Float(decoded.count))
    }
}

/// Soundcore can deliver over a second of buffered Opus in a single startup
/// burst. Keep only the newest 160 ms so the stream catches up to live speech.
struct LivePCM {
    static let packet = 320
    private var samples: [Float]
    init(capacity: Int = 8 * packet) {
        precondition(capacity > 0)
        samples = Array(repeating: 0, count: capacity)
    }
    private var head = 0
    private(set) var count = 0

    mutating func append(_ input: [Float]) {
        for sample in input {
            samples[(head + count) % samples.count] = sample
            if count == samples.count { head = (head + 1) % samples.count }
            else { count += 1 }
        }
    }

    mutating func render(into output: UnsafeMutableBufferPointer<Float>) {
        for index in output.indices {
            guard count > 0 else { output[index] = 0; continue }
            output[index] = samples[head]
            head = (head + 1) % samples.count
            count -= 1
        }
    }
}

/// Core Audio pulls at a steady cadence, independent of BLE packet arrivals.
/// Dispose waits for callbacks, so they must never wait for the main actor.
@MainActor
final class VirtualMicrophone {
    private var queue: AudioQueueRef?
    private struct State {
        var pcm: LivePCM
        var stopping = false
        var failed = false
    }
    private let stream: OSAllocatedUnfairLock<State>
    // Include the three 20 ms buffers already submitted to Core Audio.
    var queuedSeconds: Double { stream.withLock { Double($0.pcm.count) / 48_000 + 0.06 } }
    var failed: Bool { stream.withLock { $0.failed } }

    let device: AudioRoute

    init(device: AudioRoute, siri: Bool = false) throws {
        self.device = device
        let rate = siri ? 48_000 : 16_000
        let packetSize = rate / 50
        stream = OSAllocatedUnfairLock(initialState: State(pcm: LivePCM(capacity: packetSize * (siri ? 100 : 8))))
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1) else {
            throw SoundcoreProtocol.Failure.decode
        }
        var description = format.streamDescription.pointee
        description.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        var output: AudioQueueRef?
        let callbacks = DispatchQueue(label: "com.vibebridge.audio.recycle")
        let result = AudioQueueNewOutputWithDispatchQueue(&output, &description, 0, callbacks) { [stream] queue, buffer in
            // The callback owns this pointer only for this synchronous fill.
            let active = stream.withLockUnchecked { state in
                guard !state.stopping else { return false }
                let data = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
                state.pcm.render(into: UnsafeMutableBufferPointer(start: data, count: packetSize))
                return true
            }
            guard active else { return }
            buffer.pointee.mAudioDataByteSize = UInt32(packetSize * MemoryLayout<Float>.stride)
            if AudioQueueEnqueueBuffer(queue, buffer, 0, nil) != noErr {
                stream.withLock { $0.failed = true }
            }
        }
        guard result == noErr, let output else { throw SoundcoreProtocol.Failure.decode }
        queue = output
        var uid = device.uid as CFString
        let bound = withUnsafePointer(to: &uid) {
            AudioQueueSetProperty(output, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size))
        }
        guard bound == noErr else { stop(); throw SoundcoreProtocol.Failure.decode }
        let bytes = packetSize * MemoryLayout<Float>.stride
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(output, UInt32(bytes), &buffer) == noErr, let buffer else {
                stop()
                throw SoundcoreProtocol.Failure.decode
            }
            memset(buffer.pointee.mAudioData, 0, bytes)
            buffer.pointee.mAudioDataByteSize = UInt32(bytes)
            guard AudioQueueEnqueueBuffer(output, buffer, 0, nil) == noErr else {
                stop()
                throw SoundcoreProtocol.Failure.decode
            }
        }
        guard AudioQueueStart(output, nil) == noErr else {
            stop()
            throw SoundcoreProtocol.Failure.decode
        }
    }

    func append(_ samples: [Float]) {
        guard queue != nil else { return }
        stream.withLock { $0.pcm.append(samples) }
    }

    func stop() {
        guard let output = queue else { return }
        queue = nil
        stream.withLock { $0.stopping = true }
        AudioQueueDispose(output, true)
    }
}
