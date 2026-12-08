import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import RecBarCore

@Suite("MovieWriter end to end", .serialized)
struct MovieWriterTests {
    private func makeFrame(width: Int, height: Int, luma: UInt8) -> CMSampleBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            memset(y, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * height)
        }
        if let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * height / 2)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: 999, timescale: 1), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private func write(codec: VideoCodec) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recbar-test-\(UUID().uuidString).mp4")
        let writer = try MovieWriter(url: url, width: 640, height: 360, fps: 30, codec: codec, includeAudio: true)
        #expect(writer.start())

        // 2 seconds of video at 30 fps with a 1-second "static screen" gap in the middle.
        var mixer = AudioMixer(sourceIDs: [0, 1])
        var appended = 0
        for i in 0..<60 where !(20..<50).contains(i) {
            let frame = makeFrame(width: 640, height: 360, luma: UInt8(16 + i * 3))!
            while true {
                if writer.appendVideo(frame, at: CMTime(value: CMTimeValue(i), timescale: 30)) { appended += 1; break }
                try await Task.sleep(for: .milliseconds(2))
                if writer.failed { break }
            }
            // ~1/30 s of audio per frame from both sources, as a 440 Hz tone and quiet noise.
            let frames = 1_600
            let start = Int64(i) * Int64(frames)
            let tone = (0..<frames).flatMap { n -> [Float] in
                let v = Float(sin(2 * Double.pi * 440 * Double(start + Int64(n)) / 48_000) * 0.3)
                return [v, v]
            }
            mixer.push(source: 0, startFrame: start, samples: tone)
            mixer.push(source: 1, startFrame: start, samples: [Float](repeating: 0.01, count: frames * 2))
            while let block = mixer.pull() { writer.appendAudio(block) }
        }
        while let block = mixer.pull(flush: true) { writer.appendAudio(block) }
        #expect(appended == 30)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            writer.finish(endTime: CMTime(value: 2, timescale: 1)) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
        return url
    }

    @Test("Writes a playable MP4 with one video and one AAC track", arguments: [VideoCodec.hevc, .h264])
    func writesPlayableFile(codec: VideoCodec) async throws {
        let url = try await write(codec: codec)
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 2.0) < 0.1)

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        #expect(audioTracks.count == 1)

        let size = try await videoTracks[0].load(.naturalSize)
        #expect(size == CGSize(width: 640, height: 360))

        let formats = try await videoTracks[0].load(.formatDescriptions)
        let subtype = formats.first.map { CMFormatDescriptionGetMediaSubType($0) }
        #expect(subtype == (codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264))

        let audioFormats = try await audioTracks[0].load(.formatDescriptions)
        let asbd = audioFormats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        #expect(asbd?.mFormatID == kAudioFormatMPEG4AAC)
        #expect(asbd?.mSampleRate == 48_000)
        #expect(asbd?.mChannelsPerFrame == 2)

        let audioDuration = try await audioTracks[0].load(.timeRange).duration.seconds
        #expect(audioDuration > 1.9)
    }

    @Test("PCMConverter turns 44.1 kHz mono into 48 kHz interleaved stereo")
    func converterResamplesMono() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false)!
        let frames: AVAudioFrameCount = 4_410
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        for i in 0..<Int(frames) { pcm.floatChannelData![0][i] = 0.5 }

        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: desc!, sampleCount: CMItemCount(frames), presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)

        let converter = PCMConverter()
        // A streaming resampler holds back a few ms of latency, so per-buffer counts vary;
        // over 1 s of 44.1 kHz input the total must be 1 s (48 000 frames) minus that latency.
        var total = 0
        var out: [Float] = []
        for _ in 0..<10 {
            out = try #require(converter.convert(sample!))
            total += out.count / 2
        }
        #expect(total > 48_000 - 512 && total <= 48_000)
        let outFrames = out.count / 2
        // Mono is copied to both channels.
        let mid = (outFrames / 2) * 2
        #expect(abs(out[mid] - 0.5) < 0.02)
        #expect(out[mid] == out[mid + 1])
    }
}
