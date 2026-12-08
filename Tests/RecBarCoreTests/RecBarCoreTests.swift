import CoreMedia
import Foundation
import Testing
@testable import RecBarCore

private func sec(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }

@Suite("RecordingTimeline")
struct RecordingTimelineTests {
    @Test("Starts at zero on the first frame and drops earlier samples")
    func startsAtFirstFrame() {
        var t = RecordingTimeline()
        #expect(t.map(sec(100)) == nil)
        t.startIfNeeded(at: sec(100))
        #expect(t.map(sec(100)) == .zero)
        #expect(t.map(sec(101.5))?.seconds == 1.5)
        #expect(t.map(sec(99)) == nil)
        t.startIfNeeded(at: sec(200)) // ignored
        #expect(t.origin == sec(100))
    }

    @Test("Pausing drops samples and removes the paused time")
    func pauseRemovesGap() {
        var t = RecordingTimeline()
        t.startIfNeeded(at: sec(10))
        t.pause(at: sec(15))
        #expect(t.map(sec(16)) == nil)
        #expect(t.elapsed(at: sec(30)).seconds == 5)
        t.resume(at: sec(20))
        #expect(t.map(sec(20))?.seconds == 5)
        #expect(t.map(sec(21))?.seconds == 6)
        // A second pause adds up.
        t.pause(at: sec(22))
        t.resume(at: sec(25))
        #expect(t.map(sec(26))?.seconds == 8)
        #expect(t.elapsed(at: sec(26)).seconds == 8)
    }

    @Test("A pause before the first frame removes nothing")
    func pauseBeforeStart() {
        var t = RecordingTimeline()
        t.pause(at: sec(1))
        t.resume(at: sec(5))
        t.startIfNeeded(at: sec(6))
        #expect(t.map(sec(7))?.seconds == 1)
    }
}

@Suite("AudioMixer")
struct AudioMixerTests {
    private func stereo(_ value: Float, frames: Int) -> [Float] { [Float](repeating: value, count: frames * 2) }

    @Test("A single source passes straight through")
    func singleSource() {
        var m = AudioMixer(sourceIDs: [0])
        m.push(source: 0, startFrame: 0, samples: stereo(0.25, frames: 100))
        let block = m.pull()
        #expect(block?.startFrame == 0)
        #expect(block?.frameCount == 100)
        #expect(block?.samples.allSatisfy { $0 == 0.25 } == true)
        #expect(m.pull() == nil)
    }

    @Test("Two sources are summed where they overlap")
    func sumsSources() {
        var m = AudioMixer(sourceIDs: [0, 1])
        m.push(source: 0, startFrame: 0, samples: stereo(0.2, frames: 100))
        // Waits for the second source (within the latency cap).
        #expect(m.pull() == nil)
        m.push(source: 1, startFrame: 0, samples: stereo(0.3, frames: 60))
        let block = m.pull()!
        #expect(block.frameCount == 60)
        #expect(abs(block.samples[0] - 0.5) < 1e-6)
        // Source 0's remaining 40 frames come out once source 1 catches up.
        m.push(source: 1, startFrame: 60, samples: stereo(0.1, frames: 40))
        let next = m.pull()!
        #expect(next.startFrame == 60)
        #expect(next.frameCount == 40)
        #expect(abs(next.samples[0] - 0.3) < 1e-6)
    }

    @Test("A silent source holds output back only up to the latency cap")
    func latencyCap() {
        var m = AudioMixer(sourceIDs: [0, 1], maxLatencyFrames: 100)
        m.push(source: 0, startFrame: 0, samples: stereo(0.5, frames: 300))
        let block = m.pull()!
        #expect(block.frameCount == 200)
        #expect(block.samples.allSatisfy { $0 == 0.5 })
    }

    @Test("Gaps are filled with silence and output is clipped")
    func gapsAndClipping() {
        var m = AudioMixer(sourceIDs: [0, 1])
        m.push(source: 0, startFrame: 0, samples: stereo(0.9, frames: 10))
        m.push(source: 0, startFrame: 20, samples: stereo(0.9, frames: 10))
        m.push(source: 1, startFrame: 0, samples: stereo(0.9, frames: 30))
        let block = m.pull()!
        #expect(block.frameCount == 30)
        #expect(block.samples[0] == 1.0) // 1.8 clipped
        #expect(abs(block.samples[15 * 2] - 0.9) < 1e-6) // gap in source 0
    }

    @Test("Late samples for already-emitted time are dropped; flush drains everything")
    func lateAndFlush() {
        var m = AudioMixer(sourceIDs: [0])
        m.push(source: 0, startFrame: 0, samples: stereo(0.1, frames: 50))
        _ = m.pull()
        m.push(source: 0, startFrame: 40, samples: stereo(0.2, frames: 20))
        let block = m.pull(flush: true)!
        #expect(block.startFrame == 50)
        #expect(block.frameCount == 10)
        #expect(m.emittedFrames == 60)
    }
}

@Suite("CaptureGeometry")
struct CaptureGeometryTests {
    @Test("Converts an AppKit rect to a display-local, top-left rect")
    func displayLocal() {
        // Secondary screen to the right of a 1512×982 main screen, 1920×1080, bottom-aligned.
        let screen = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let selection = CGRect(x: 1612, y: 80, width: 800, height: 600)
        let local = CaptureGeometry.displayLocalRect(cocoaRect: selection, screenFrame: screen)
        #expect(local == CGRect(x: 100, y: 400, width: 800, height: 600))
    }

    @Test("Clips a selection to its screen")
    func clipsToScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let local = CaptureGeometry.displayLocalRect(cocoaRect: CGRect(x: 900, y: 700, width: 300, height: 300), screenFrame: screen)
        #expect(local == CGRect(x: 900, y: 0, width: 100, height: 100))
    }

    @Test("Quartz to AppKit flips around the primary screen")
    func quartzFlip() {
        let r = CaptureGeometry.cocoaRect(fromQuartz: CGRect(x: 10, y: 20, width: 300, height: 200), primaryScreenHeight: 1000)
        #expect(r == CGRect(x: 10, y: 780, width: 300, height: 200))
    }

    @Test("Output size scales, caps and rounds to even numbers")
    func outputSize() {
        let native = CaptureGeometry.outputPixelSize(pointSize: CGSize(width: 1512, height: 982), scale: 2)
        #expect(native.width == 3024 && native.height == 1964)

        let capped = CaptureGeometry.outputPixelSize(pointSize: CGSize(width: 1512, height: 982), scale: 2, cap: CGSize(width: 1920, height: 1080))
        #expect(capped.width <= 1920 && capped.height <= 1080)
        #expect(capped.width % 2 == 0 && capped.height % 2 == 0)

        let portrait = CaptureGeometry.outputPixelSize(pointSize: CGSize(width: 801, height: 1601), scale: 1, cap: CGSize(width: 1920, height: 1080))
        #expect(portrait.width == 800 && portrait.height == 1600)

        let odd = CaptureGeometry.outputPixelSize(pointSize: CGSize(width: 333, height: 211), scale: 1)
        #expect(odd.width == 332 && odd.height == 210)
    }
}

@Suite("RecordingFileNamer")
struct FileNamerTests {
    @Test("Names files by date and avoids collisions")
    func naming() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 8; comps.hour = 14; comps.minute = 3; comps.second = 22
        let date = Calendar.current.date(from: comps)!
        let folder = URL(fileURLWithPath: "/tmp/recbar-tests", isDirectory: true)

        let first = RecordingFileNamer.fileURL(in: folder, date: date, exists: { _ in false })
        #expect(first.lastPathComponent == "RecBar 2026-12-08 at 14.03.22.mp4")

        let taken: Set<String> = ["RecBar 2026-12-08 at 14.03.22.mp4", "RecBar 2026-12-08 at 14.03.22 2.mp4"]
        let third = RecordingFileNamer.fileURL(in: folder, date: date, exists: { taken.contains($0.lastPathComponent) })
        #expect(third.lastPathComponent == "RecBar 2026-12-08 at 14.03.22 3.mp4")
    }

    @Test("Formats durations")
    func durations() {
        #expect(RecordingFileNamer.formatDuration(0) == "0:00")
        #expect(RecordingFileNamer.formatDuration(65.9) == "1:05")
        #expect(RecordingFileNamer.formatDuration(3725) == "1:02:05")
    }
}
