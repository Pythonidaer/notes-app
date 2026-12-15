import Foundation

enum AudioTimeFormat {
    /// The recorder's large clock: `01:05.42`, or `1:01:05.42` past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let hundredths = Int((max(0, seconds) * 100).rounded(.down))
        let fraction = hundredths % 100
        let whole = hundredths / 100
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%02d", hours, minutes, secs, fraction)
        }
        return String(format: "%02d:%02d.%02d", minutes, secs, fraction)
    }

    /// The small header time and waveform ticks: `00:07`, `12:30`, `1:02:03`.
    static func short(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
