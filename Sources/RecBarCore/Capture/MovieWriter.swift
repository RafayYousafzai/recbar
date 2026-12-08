@preconcurrency import AVFoundation
import CoreMedia
import VideoToolbox

public enum RecBarError: LocalizedError {
    case writerSetupFailed(String)
    case nothingRecorded
    case screenPermissionDenied
    case targetUnavailable
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .writerSetupFailed(let detail): return "Couldn't create the video file. \(detail)"
        case .nothingRecorded: return "Nothing was recorded."
        case .screenPermissionDenied: return "RecBar needs Screen Recording permission. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording, then try again."
        case .targetUnavailable: return "That screen or window is no longer available."
        case .writeFailed(let detail): return "Saving the recording failed. \(detail)"
        }
    }
}

/// Wraps AVAssetWriter: hardware HEVC/H.264 video plus one AAC track. Not thread-safe; use from one queue.
final class MovieWriter {
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private var audioFormat: CMAudioFormatDescription?
    private(set) var started = false
    private(set) var lastVideoTime: CMTime = .negativeInfinity
    private(set) var lastAudioEnd: CMTime = .zero
    private(set) var droppedVideoFrames = 0

    init(url: URL, width: Int, height: Int, fps: Int, codec: VideoCodec, includeAudio: Bool) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw RecBarError.writerSetupFailed(error.localizedDescription)
        }
        // No "fast start" rewrite on stop: it would copy the whole file, which is slow for long recordings.
        writer.shouldOptimizeForNetworkUse = false

        let pixels = Double(width * height * fps)
        let bitsPerPixel = codec == .hevc ? 0.045 : 0.08
        let bitrate = Int(min(45_000_000, max(2_000_000, pixels * bitsPerPixel)))

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2,
            AVVideoAllowFrameReorderingKey: false
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        } else {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw RecBarError.writerSetupFailed("The video format isn't supported.") }
        writer.add(video)
        videoInput = video

        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioMixer.sampleRate,
                AVNumberOfChannelsKey: AudioMixer.channels,
                AVEncoderBitRateKey: 160_000
            ]
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audio.expectsMediaDataInRealTime = true
            guard writer.canAdd(audio) else { throw RecBarError.writerSetupFailed("The audio format isn't supported.") }
            writer.add(audio)
            audioInput = audio
        } else {
            audioInput = nil
        }
    }

    func start() -> Bool {
        guard !started else { return true }
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        started = true
        return true
    }

    var failed: Bool { writer.status == .failed }
    var errorDescription: String { writer.error?.localizedDescription ?? "Unknown error." }

    /// Appends a captured frame at `time` on the output timeline.
    @discardableResult
    func appendVideo(_ sample: CMSampleBuffer, at time: CMTime) -> Bool {
        guard started, writer.status == .writing, time > lastVideoTime else { return false }
        guard videoInput.isReadyForMoreMediaData else {
            droppedVideoFrames += 1
            return false
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var retimed: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &retimed
        ) == noErr, let retimed else { return false }
        guard videoInput.append(retimed) else { return false }
        lastVideoTime = time
        return true
    }

    /// Appends a mixed block of interleaved Float32 stereo at 48 kHz.
    func appendAudio(_ block: AudioMixer.Block) {
        guard started, writer.status == .writing, let audioInput, block.frameCount > 0 else { return }
        guard audioInput.isReadyForMoreMediaData else { return }
        guard let buffer = makeAudioSampleBuffer(block) else { return }
        if audioInput.append(buffer) {
            lastAudioEnd = CMTime(value: block.startFrame + Int64(block.frameCount), timescale: CMTimeScale(AudioMixer.sampleRate))
        }
    }

    func finish(endTime: CMTime, completion: @escaping @Sendable (Error?) -> Void) {
        guard started, writer.status == .writing else {
            writer.cancelWriting()
            completion(RecBarError.nothingRecorded)
            return
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let end = CMTimeMaximum(endTime, CMTimeMaximum(lastVideoTime, lastAudioEnd))
        writer.endSession(atSourceTime: end)
        nonisolated(unsafe) let w = writer
        writer.finishWriting {
            if w.status == .completed {
                completion(nil)
            } else {
                completion(RecBarError.writeFailed(w.error?.localizedDescription ?? ""))
            }
        }
    }

    func cancel() {
        if started { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    private func makeAudioSampleBuffer(_ block: AudioMixer.Block) -> CMSampleBuffer? {
        if audioFormat == nil {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: AudioMixer.sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 8,
                mFramesPerPacket: 1,
                mBytesPerFrame: 8,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat
            )
        }
        guard let audioFormat else { return nil }

        let byteCount = block.samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer
        ) == noErr, let blockBuffer else { return nil }

        let copied = block.samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount
            )
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        let pts = CMTime(value: block.startFrame, timescale: CMTimeScale(AudioMixer.sampleRate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: audioFormat,
            sampleCount: block.frameCount, presentationTimeStamp: pts, packetDescriptions: nil,
            sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }
}

/// Converts captured audio (any rate, any channel count) to 48 kHz interleaved stereo Float32.
final class PCMConverter {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?

    func convert(_ sample: CMSampleBuffer) -> [Float]? {
        guard let desc = sample.formatDescription else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        let frames = AVAudioFrameCount(sample.numSamples)
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
        ) == noErr else { return nil }

        // Resample to 48 kHz Float32 (deinterleaved), keeping the source channel count.
        let pcm: AVAudioPCMBuffer
        let needsConversion = format.sampleRate != AudioMixer.sampleRate
            || format.commonFormat != .pcmFormatFloat32
            || format.isInterleaved
        if needsConversion {
            if inputFormat != format {
                inputFormat = format
                outputFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: AudioMixer.sampleRate,
                    channels: max(1, format.channelCount), interleaved: false
                )
                converter = outputFormat.flatMap { AVAudioConverter(from: format, to: $0) }
            }
            guard let converter, let outputFormat else { return nil }
            let capacity = AVAudioFrameCount(Double(frames) * AudioMixer.sampleRate / format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
            nonisolated(unsafe) var fed = false
            nonisolated(unsafe) let source = input
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return source
            }
            guard error == nil else { return nil }
            pcm = out
        } else {
            pcm = input
        }

        // Interleave to stereo: duplicate mono, keep the first two channels otherwise.
        guard let data = pcm.floatChannelData else { return nil }
        let n = Int(pcm.frameLength)
        let left = data[0]
        let right = pcm.format.channelCount > 1 ? data[1] : data[0]
        var out = [Float](repeating: 0, count: n * 2)
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<n {
                o[2 * i] = left[i]
                o[2 * i + 1] = right[i]
            }
        }
        return out
    }
}
