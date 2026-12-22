import AVFoundation

enum BridgeError: Error { case audioFormat, opusConverter, opusDecode(String) }

final class OpusDecoder {
    let pcmFormat: AVAudioFormat
    private let sourceFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init() throws {
        var opusDescription = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 960,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let sourceFormat = AVAudioFormat(streamDescription: &opusDescription),
              let pcmFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
              ) else {
            throw BridgeError.audioFormat
        }
        guard let converter = AVAudioConverter(from: sourceFormat, to: pcmFormat) else {
            throw BridgeError.opusConverter
        }
        self.sourceFormat = sourceFormat
        self.pcmFormat = pcmFormat
        self.converter = converter
    }

    func decode(_ packet: Data) throws -> AVAudioPCMBuffer? {
        guard !packet.isEmpty else { return nil }

        let compressed = AVAudioCompressedBuffer(
            format: sourceFormat,
            packetCapacity: 1,
            maximumPacketSize: packet.count
        )
        compressed.packetCount = 1
        compressed.byteLength = UInt32(packet.count)
        packet.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress else { return }
            memcpy(compressed.data, source, packet.count)
        }
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 960,
            mDataByteSize: UInt32(packet.count)
        )

        guard let output = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 5_760) else {
            throw BridgeError.audioFormat
        }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return compressed
        }
        if status == .error {
            throw BridgeError.opusDecode(conversionError?.localizedDescription ?? "unknown error")
        }
        return output.frameLength > 0 ? output : nil
    }
}
