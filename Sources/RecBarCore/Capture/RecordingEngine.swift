@preconcurrency import AVFoundation
import CoreMedia
@preconcurrency import ScreenCaptureKit

public struct RecordingConfiguration: Sendable {
    public var outputURL: URL
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var fps: Int
    public var codec: VideoCodec
    public var captureSystemAudio: Bool
    public var captureMicrophone: Bool
    public var microphoneDeviceID: String?
    public var showsCursor: Bool
    /// Display-local, top-left-origin point rect for area recordings.
    public var sourceRect: CGRect?

    public var hasAudio: Bool { captureSystemAudio || captureMicrophone }
}

/// Runs one recording: an SCStream feeding a MovieWriter.
/// All capture state lives on `queue`; the public methods are safe to call from any thread.
public final class RecordingEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private enum AudioSource: Int { case system = 0, microphone = 1 }

    private let queue = DispatchQueue(label: "com.rafay.recbar.capture", qos: .userInteractive)
    private let configuration: RecordingConfiguration
    private var stream: SCStream?
    private var writer: MovieWriter?
    private var timeline = RecordingTimeline()
    private var mixer: AudioMixer?
    private var converters: [AudioSource: PCMConverter] = [:]
    private var nextExpectedFrame: [AudioSource: Int64] = [:]
    private var lastVideoSample: CMSampleBuffer?
    private var finished = false

    /// Called on the main queue if capture ends without `stop()`
    /// (the display was unplugged, the window closed, or the user stopped sharing from the menu bar).
    public var onUnexpectedStop: (@MainActor @Sendable (Result<URL, Error>) -> Void)?

    public init(configuration: RecordingConfiguration) {
        self.configuration = configuration
        super.init()
    }

    // MARK: - Control

    public func start(filter: SCContentFilter) async throws {
        let c = configuration
        let writer = try MovieWriter(
            url: c.outputURL, width: c.pixelWidth, height: c.pixelHeight,
            fps: c.fps, codec: c.codec, includeAudio: c.hasAudio
        )

        let config = SCStreamConfiguration()
        config.width = c.pixelWidth
        config.height = c.pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(c.fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 6
        config.showsCursor = c.showsCursor
        config.scalesToFit = true
        config.preservesAspectRatio = true
        if let rect = c.sourceRect { config.sourceRect = rect }

        if c.captureSystemAudio {
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = Int(AudioMixer.sampleRate)
            config.channelCount = AudioMixer.channels
        }
        if c.captureMicrophone {
            config.captureMicrophone = true
            if let id = c.microphoneDeviceID { config.microphoneCaptureDeviceID = id }
        }

        var sources: [Int] = []
        if c.captureSystemAudio { sources.append(AudioSource.system.rawValue) }
        if c.captureMicrophone { sources.append(AudioSource.microphone.rawValue) }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if c.captureSystemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if c.captureMicrophone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }

        queue.sync {
            self.writer = writer
            self.mixer = sources.isEmpty ? nil : AudioMixer(sourceIDs: sources)
            self.stream = stream
        }

        do {
            try await stream.startCapture()
        } catch {
            queue.sync { writer.cancel(); self.writer = nil; self.stream = nil }
            throw error
        }
    }

    public func pause() {
        let now = Self.hostNow()
        queue.async { self.timeline.pause(at: now) }
    }

    public func resume() {
        let now = Self.hostNow()
        queue.async {
            self.timeline.resume(at: now)
            // Audio after a pause starts a new run; don't bridge across it.
            self.nextExpectedFrame.removeAll()
        }
    }

    public var elapsedSeconds: Double {
        let now = Self.hostNow()
        return queue.sync { timeline.elapsed(at: now).seconds }
    }

    /// Stops capture and finishes the file.
    public func stop() async throws -> URL {
        let stream = queue.sync { self.stream }
        try? await stream?.stopCapture()
        return try await finalize()
    }

    /// Stops capture and deletes the file.
    public func cancel() async {
        let stream = queue.sync { self.stream }
        try? await stream?.stopCapture()
        queue.sync {
            finished = true
            writer?.cancel()
            writer = nil
            self.stream = nil
            lastVideoSample = nil
        }
    }

    private func finalize() async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            queue.async {
                guard !self.finished, let writer = self.writer else {
                    cont.resume(throwing: RecBarError.nothingRecorded)
                    return
                }
                self.finished = true
                // Drain any buffered audio.
                while let block = self.mixer?.pull(flush: true) { writer.appendAudio(block) }
                let end = self.timeline.elapsed(at: Self.hostNow())
                self.lastVideoSample = nil
                self.stream = nil
                let url = writer.url
                writer.finish(endTime: end) { error in
                    if let error {
                        if case RecBarError.nothingRecorded = error { try? FileManager.default.removeItem(at: url) }
                        cont.resume(throwing: error)
                    } else {
                        cont.resume(returning: url)
                    }
                }
                self.writer = nil
            }
        }
    }

    // MARK: - SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Hop onto the capture queue asynchronously: this callback's thread isn't guaranteed.
        queue.async { [weak self] in
            // If stop() or cancel() already ran, the stream stopping is expected.
            guard let self, !self.finished else { return }
            Task {
                let result: Result<URL, Error>
                do {
                    result = .success(try await self.finalize())
                } catch {
                    result = .failure(error)
                }
                let handler = self.onUnexpectedStop
                await MainActor.run { handler?(result) }
            }
        }
    }

    // MARK: - SCStreamOutput (on `queue`)

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finished, sampleBuffer.isValid, let writer else { return }
        switch type {
        case .screen:
            handleVideo(sampleBuffer, writer: writer)
        case .audio:
            handleAudio(sampleBuffer, source: .system, writer: writer)
        case .microphone:
            handleAudio(sampleBuffer, source: .microphone, writer: writer)
        @unknown default:
            break
        }
    }

    private func handleVideo(_ sample: CMSampleBuffer, writer: MovieWriter) {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let rawStatus = attachments.first?[.status] as? Int,
            SCFrameStatus(rawValue: rawStatus) == .complete,
            sample.imageBuffer != nil
        else { return }

        let pts = sample.presentationTimeStamp
        if !timeline.hasStarted {
            guard !timeline.isPaused else { return }
            timeline.startIfNeeded(at: pts)
            guard writer.start() else { return }
        }
        guard let t = timeline.map(pts) else { return }
        if writer.appendVideo(sample, at: t) {
            lastVideoSample = sample
        }
    }

    private func handleAudio(_ sample: CMSampleBuffer, source: AudioSource, writer: MovieWriter) {
        guard timeline.hasStarted, let t = timeline.map(sample.presentationTimeStamp) else { return }
        let converter = converters[source] ?? PCMConverter()
        converters[source] = converter
        guard let samples = converter.convert(sample), !samples.isEmpty else { return }

        // Keep each source continuous: small clock jitter would otherwise click as tiny gaps.
        var start = Int64((t.seconds * AudioMixer.sampleRate).rounded())
        if let expected = nextExpectedFrame[source], abs(start - expected) < 960 { start = expected }
        nextExpectedFrame[source] = start + Int64(samples.count / AudioMixer.channels)

        mixer?.push(source: source.rawValue, startFrame: start, samples: samples)
        while let block = mixer?.pull() { writer.appendAudio(block) }

        repeatLastFrameIfStale(at: t, writer: writer)
    }

    /// When the screen is static, ScreenCaptureKit sends no frames. AVAssetWriter then stops
    /// accepting audio while it waits to interleave video, so the last frame is repeated
    /// every half second to keep the two tracks moving together.
    private func repeatLastFrameIfStale(at time: CMTime, writer: MovieWriter) {
        guard let last = lastVideoSample,
              (time - writer.lastVideoTime).seconds > 0.5 else { return }
        writer.appendVideo(last, at: time)
    }

    private static func hostNow() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }
}
