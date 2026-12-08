import CoreMedia

/// Maps capture timestamps (host clock) onto the output file's timeline.
///
/// - The file starts at zero on the first video frame.
/// - Time spent paused is removed, so a pause leaves no gap in the file.
/// - Samples captured while paused, or before the first frame, map to `nil` and are dropped.
public struct RecordingTimeline: Sendable {
    public private(set) var origin: CMTime?
    public private(set) var pausedTotal: CMTime = .zero
    public private(set) var pauseBegan: CMTime?

    public init() {}

    public var hasStarted: Bool { origin != nil }
    public var isPaused: Bool { pauseBegan != nil }

    /// Starts the timeline at `time` if it hasn't started yet.
    public mutating func startIfNeeded(at time: CMTime) {
        if origin == nil { origin = time }
    }

    public mutating func pause(at time: CMTime) {
        guard pauseBegan == nil else { return }
        pauseBegan = time
    }

    public mutating func resume(at time: CMTime) {
        guard let began = pauseBegan else { return }
        pauseBegan = nil
        // A pause that began before the first frame adds nothing to remove.
        let effectiveBegin = origin.map { CMTimeMaximum(began, $0) } ?? time
        let gap = time - effectiveBegin
        if gap > .zero { pausedTotal = pausedTotal + gap }
    }

    /// The output time for a capture timestamp, or `nil` if the sample should be dropped.
    public func map(_ time: CMTime) -> CMTime? {
        guard let origin, pauseBegan == nil else { return nil }
        let mapped = time - origin - pausedTotal
        return mapped >= .zero ? mapped : nil
    }

    /// Recorded duration (pauses excluded) as of `now`.
    public func elapsed(at now: CMTime) -> CMTime {
        guard let origin else { return .zero }
        let end = pauseBegan ?? now
        let value = end - origin - pausedTotal
        return value > .zero ? value : .zero
    }
}
