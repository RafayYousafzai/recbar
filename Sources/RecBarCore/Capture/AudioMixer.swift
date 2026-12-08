import Foundation

/// Sums several PCM sources (system audio and microphone) into one interleaved stereo stream.
///
/// Every source pushes 48 kHz interleaved Float32 stereo frames tagged with their position on
/// the output timeline (a frame index). The mixer lines them up by that index, fills gaps
/// with silence, and hands back mixed blocks in order. A source that goes quiet (macOS
/// stops sending system audio when nothing is playing) can hold the output back by at most
/// `maxLatencyFrames`; after that it is treated as silence.
public struct AudioMixer: Sendable {
    public static let sampleRate: Double = 48_000
    public static let channels = 2

    public struct Block: Equatable, Sendable {
        public let startFrame: Int64
        public let samples: [Float] // interleaved stereo
        public var frameCount: Int { samples.count / AudioMixer.channels }
    }

    private struct Source: Sendable {
        var baseFrame: Int64 = 0
        var samples: [Float] = []
        var hasData = false
        var endFrame: Int64 { baseFrame + Int64(samples.count / AudioMixer.channels) }
    }

    private var sources: [Int: Source] = [:]
    private var nextFrame: Int64 = 0
    public let maxLatencyFrames: Int64

    public init(sourceIDs: [Int], maxLatencyFrames: Int64 = 9_600) { // 200 ms
        for id in sourceIDs { sources[id] = Source() }
        self.maxLatencyFrames = maxLatencyFrames
    }

    public var emittedFrames: Int64 { nextFrame }

    /// Adds interleaved stereo samples for `source`, starting at `startFrame`.
    public mutating func push(source id: Int, startFrame: Int64, samples input: [Float]) {
        guard var src = sources[id], !input.isEmpty else { return }
        let ch = AudioMixer.channels
        var start = startFrame
        var samples = input[...]

        // Drop anything that falls before what has already been emitted.
        if start < nextFrame {
            let skip = Int(min(Int64(samples.count / ch), nextFrame - start))
            samples = samples.dropFirst(skip * ch)
            start += Int64(skip)
            if samples.isEmpty { return }
        }

        if !src.hasData {
            src.baseFrame = start
            src.samples = Array(samples)
            src.hasData = true
        } else {
            let end = src.endFrame
            if start > end {
                // Gap: fill with silence.
                src.samples.append(contentsOf: repeatElement(0, count: Int(start - end) * ch))
                src.samples.append(contentsOf: samples)
            } else if start < end {
                // Overlap (clock jitter): keep what we have, append only the new tail.
                let overlap = Int(end - start)
                if overlap * ch < samples.count {
                    src.samples.append(contentsOf: samples.dropFirst(overlap * ch))
                }
            } else {
                src.samples.append(contentsOf: samples)
            }
        }
        sources[id] = src
    }

    /// Returns the next mixed block, or `nil` if nothing is ready yet.
    /// With `flush`, everything buffered is emitted.
    public mutating func pull(flush: Bool = false) -> Block? {
        let active = sources.values.filter(\.hasData)
        guard !active.isEmpty else { return nil }

        let ends = active.map(\.endFrame)
        let maxEnd = ends.max()!
        var target: Int64
        if flush || sources.count == 1 {
            target = maxEnd
        } else {
            // Wait for every source (including ones that have sent nothing yet), but only up to the latency cap.
            let minEnd = sources.values.allSatisfy(\.hasData) ? ends.min()! : nextFrame
            target = max(minEnd, maxEnd - maxLatencyFrames)
        }
        guard target > nextFrame else { return nil }

        let ch = AudioMixer.channels
        let frameCount = Int(target - nextFrame)
        var out = [Float](repeating: 0, count: frameCount * ch)

        for (id, var src) in sources where src.hasData {
            let overlapStart = max(nextFrame, src.baseFrame)
            let overlapEnd = min(target, src.endFrame)
            if overlapEnd > overlapStart {
                let srcOffset = Int(overlapStart - src.baseFrame) * ch
                let dstOffset = Int(overlapStart - nextFrame) * ch
                let n = Int(overlapEnd - overlapStart) * ch
                src.samples.withUnsafeBufferPointer { s in
                    out.withUnsafeMutableBufferPointer { d in
                        for i in 0..<n { d[dstOffset + i] += s[srcOffset + i] }
                    }
                }
            }
            // Discard consumed samples.
            let consumed = Int(max(0, min(target, src.endFrame) - src.baseFrame))
            if consumed > 0 {
                src.samples.removeFirst(consumed * ch)
                src.baseFrame += Int64(consumed)
            }
            if src.baseFrame < target && src.samples.isEmpty { src.baseFrame = target }
            sources[id] = src
        }

        for i in out.indices { out[i] = min(1, max(-1, out[i])) }

        let block = Block(startFrame: nextFrame, samples: out)
        nextFrame = target
        return block
    }
}
