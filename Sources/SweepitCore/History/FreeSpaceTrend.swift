import Foundation

/// Chart-ready 30-day free-space series with clean-run markers and a one-line summary.
public struct FreeSpaceTrend: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Identifiable {
        public let date: Date
        public let freeBytes: Int64
        public var id: Date { date }
    }

    /// A past clean run placed on the line at its finish time. Runs that only moved items to the Trash
    /// freed nothing yet, so they have no marker.
    public struct CleanMarker: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let date: Date
        public let freeBytes: Int64
        public let bytesFreed: Int64

        public var label: String {
            "Cleaned \(ByteFormatting.string(from: bytesFreed))"
        }
    }

    public static let windowDays = 30
    /// Changes smaller than this read as "No change".
    public static let noChangeBytes: Int64 = 100_000_000

    public let points: [Point]
    public let markers: [CleanMarker]
    public let summary: String
    /// Latest minus reference free space; `nil` while history starts today.
    public let deltaBytes: Int64?
    /// `true` once there are at least two samples to draw a line through.
    public var canDrawLine: Bool { points.count >= 2 }

    public static let empty = FreeSpaceTrend(points: [], markers: [], summary: "History starts today", deltaBytes: nil)

    public init(points: [Point], markers: [CleanMarker], summary: String, deltaBytes: Int64?) {
        self.points = points
        self.markers = markers
        self.summary = summary
        self.deltaBytes = deltaBytes
    }

    /// Builds the trend from recorded volume samples and operation-log runs.
    ///
    /// The summary compares the latest sample with the earliest one from the previous six days,
    /// named by weekday ("Down 4.2 GB since Tuesday"). Older references use a short date. When every
    /// sample is from today, or there are fewer than two, it reads "History starts today".
    public static func build(
        samples: [HistoryVolumeSample],
        cleanRuns: [ReclaimRunSummary],
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> FreeSpaceTrend {
        let windowStart = calendar.startOfDay(for: now).addingTimeInterval(-Double(windowDays) * 86_400)
        let points = samples
            .filter { $0.date >= windowStart && $0.date <= now.addingTimeInterval(3_600) }
            .sorted { $0.date < $1.date }
            .map { Point(date: $0.date, freeBytes: $0.freeBytes) }

        guard let first = points.first, let last = points.last else {
            return .empty
        }

        let markers: [CleanMarker] = cleanRuns
            .filter { $0.bytesFreedNow > 0 && $0.finishedAt >= first.date && $0.finishedAt <= now }
            .sorted { $0.finishedAt < $1.finishedAt }
            .map { run in
                CleanMarker(
                    id: run.id,
                    date: run.finishedAt,
                    freeBytes: interpolatedFree(at: run.finishedAt, points: points),
                    bytesFreed: run.bytesFreedNow
                )
            }

        let (summary, delta) = summaryLine(points: points, latest: last, now: now, calendar: calendar, locale: locale)
        return FreeSpaceTrend(points: points, markers: markers, summary: summary, deltaBytes: delta)
    }

    static func summaryLine(
        points: [Point],
        latest: Point,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> (String, Int64?) {
        let today = calendar.startOfDay(for: now)
        guard points.count >= 2, let first = points.first, first.date < today else {
            return ("History starts today", nil)
        }

        // Earliest sample from the previous six days names an unambiguous weekday.
        let weekStart = today.addingTimeInterval(-6 * 86_400)
        let reference: Point
        let label: String
        if let inWeek = points.first(where: { $0.date >= weekStart && $0.date < today }) {
            reference = inWeek
            label = format(inWeek.date, template: "EEEE", calendar: calendar, locale: locale)
        } else if let older = points.last(where: { $0.date < weekStart }) {
            reference = older
            label = format(older.date, template: "MMMd", calendar: calendar, locale: locale)
        } else {
            return ("History starts today", nil)
        }

        let delta = latest.freeBytes - reference.freeBytes
        if abs(delta) < noChangeBytes {
            return ("No change since \(label)", delta)
        }
        let amount = ByteFormatting.string(from: abs(delta))
        return (delta < 0 ? "Down \(amount) since \(label)" : "Up \(amount) since \(label)", delta)
    }

    static func interpolatedFree(at date: Date, points: [Point]) -> Int64 {
        guard let first = points.first, let last = points.last else { return 0 }
        if date <= first.date { return first.freeBytes }
        if date >= last.date { return last.freeBytes }
        guard let upperIndex = points.firstIndex(where: { $0.date >= date }), upperIndex > 0 else {
            return last.freeBytes
        }
        let lower = points[upperIndex - 1]
        let upper = points[upperIndex]
        let span = upper.date.timeIntervalSince(lower.date)
        guard span > 0 else { return upper.freeBytes }
        let fraction = date.timeIntervalSince(lower.date) / span
        return lower.freeBytes + Int64(Double(upper.freeBytes - lower.freeBytes) * fraction)
    }

    private static func format(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
