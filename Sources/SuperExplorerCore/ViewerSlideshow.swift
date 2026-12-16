import Foundation

/// **The slideshow's rules (X18).** The viewer's sequence full screen on black, one item every `interval` seconds (a video plays to its
/// end first, then the show moves on); at the last item it starts over, as a slideshow does. ← → step by hand (the clock starts again for
/// the item that comes up), Space pauses and resumes, Esc ends it. With Reduce Motion on an item replaces the one before it with no
/// cross-fade.
public enum Slideshow {
    /// Seconds an item stays (a picture; a video until it ends).
    public static let interval: TimeInterval = 3

    /// How long the cross-fade between two items lasts.
    public static let fadeDuration: TimeInterval = 0.6

    /// The index that follows `index`; the first one after the last. `nil` when there is nowhere to go (one item).
    public static func next(after index: Int, count: Int) -> Int? {
        guard count > 1, index >= 0 else { return nil }
        return (index + 1) % count
    }

    public enum Transition: String, Sendable, Equatable {
        case crossFade, none
    }

    public static func transition(reduceMotion: Bool) -> Transition { reduceMotion ? .none : .crossFade }

    /// What the clock waits for on an item: a picture (or a video that cannot play) its interval, a playing video its end.
    public enum Wait: Equatable, Sendable {
        case interval(TimeInterval)
        case videoEnd
    }

    public static func wait(isVideo: Bool, canPlay: Bool, interval: TimeInterval = Slideshow.interval) -> Wait {
        isVideo && canPlay ? .videoEnd : .interval(interval)
    }

    /// An override of the interval from the environment (`SE_SLIDESHOW_INTERVAL_MS`, e2e only): a test cannot wait three seconds for
    /// every step. Anything that is not a positive number is the default.
    public static func interval(overrideMilliseconds text: String?) -> TimeInterval {
        guard let text, let ms = Int(text.trimmingCharacters(in: .whitespaces)), ms > 0 else { return interval }
        return TimeInterval(ms) / 1000
    }
}

/// **Trimmed copies (X18).** A video is trimmed into a copy next to it — "clip (trimmed).mov", the original untouched — whose name is the
/// first one nothing has.
public enum VideoTrim {
    public static let suffix = " (trimmed)"

    /// The n-th candidate for the copy of `original` (a file name): `clip (trimmed).mov`, `clip (trimmed) 2.mov`, `clip (trimmed) 3.mov`…
    public static func copyName(for original: String, n: Int) -> String {
        let (base, ext) = FileNaming.split(original, isDirectory: false)
        let name = "\(base)\(suffix)\(ext)"
        return n <= 1 ? name : FileNaming.numbered(name, isDirectory: false, n: n)
    }

    /// The shortest trim worth exporting, in seconds.
    public static let shortest: Double = 0.1

    /// Whether `start…end` of a clip of `duration` seconds is a trim that makes a different, usable clip (not empty, not the whole clip).
    public static func isUseful(start: Double, end: Double, duration: Double) -> Bool {
        guard start.isFinite, end.isFinite, duration.isFinite, duration > 0 else { return false }
        let s = max(0, start), e = min(duration, end)
        guard e - s >= shortest else { return false }
        return s > 0.01 || e < duration - 0.01
    }

    /// "Trimmed 0:03 – 0:12" for the words under the progress.
    public static func rangeText(start: Double, end: Double) -> String {
        String(localized: "\(PreviewMediaFormat.duration(start)) – \(PreviewMediaFormat.duration(end))")
    }
}

extension VideoTrim {
    /// Put `temp` (a finished export, made on the same volume) next to `original` under the first free "name (trimmed).ext" — a rename that
    /// never replaces anything, so a name taken meanwhile is skipped, not overwritten. Returns where it landed.
    public static func place(_ temp: URL, nextTo original: URL) throws -> URL {
        try FileSystem.claimName(
            in: original.parentFolder, nameAt: { copyName(for: original.lastPathComponent, n: $0) },
            create: { try FileSystem.moveWithoutReplacing(temp, to: $0) })
    }
}
