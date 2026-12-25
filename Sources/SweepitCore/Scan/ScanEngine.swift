import Foundation

/// Runs storage probes concurrently and streams incremental `ScanSnapshot` updates.
public struct ScanEngine: Sendable {
    private let probes: [any StorageProbe]
    private let walker: DirectoryWalker
    private let environment: ProbeEnvironment

    public init(
        probes: [any StorageProbe] = BuiltInProbes.all(),
        walker: DirectoryWalker = DirectoryWalker(),
        environment: ProbeEnvironment = .live()
    ) {
        self.probes = probes
        self.walker = walker
        self.environment = environment
    }

    /// Streams snapshots as probes complete concurrently, ending with `isComplete = true`.
    public func scanStream() -> AsyncStream<ScanSnapshot> {
        let probes = self.probes
        let walker = self.walker
        let environment = self.environment.startingScan()

        return AsyncStream { continuation in
            let task = Task {
                let start = Date()
                var collected: [ScanItem] = []
                var completed = 0
                let total = probes.count

                await withTaskGroup(of: [ScanItem].self) { group in
                    for probe in probes {
                        group.addTask {
                            do {
                                try Task.checkCancellation()
                                return try await probe.run(walker: walker, environment: environment)
                            } catch {
                                return []
                            }
                        }
                    }

                    for await probeItems in group {
                        if Task.isCancelled { break }
                        completed += 1
                        collected.append(contentsOf: probeItems)
                        let snapshot = ScanSnapshot(
                            items: Self.sortItems(collected),
                            completedProbes: completed,
                            totalProbes: total,
                            isComplete: completed == total,
                            scannedAt: Date(),
                            durationSeconds: Date().timeIntervalSince(start)
                        )
                        continuation.yield(snapshot)
                    }
                }

                if !Task.isCancelled && total == 0 {
                    continuation.yield(
                        ScanSnapshot(
                            items: [],
                            completedProbes: 0,
                            totalProbes: 0,
                            isComplete: true,
                            scannedAt: Date(),
                            durationSeconds: Date().timeIntervalSince(start)
                        )
                    )
                }

                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Runs all probes to completion and returns the final snapshot.
    public func scan() async -> ScanSnapshot {
        var latest = ScanSnapshot(items: [], completedProbes: 0, totalProbes: probes.count, isComplete: true)
        for await snapshot in scanStream() {
            latest = snapshot
        }
        return latest
    }

    private static func sortItems(_ items: [ScanItem]) -> [ScanItem] {
        items.sorted { lhs, rhs in
            if lhs.risk != rhs.risk { return lhs.risk < rhs.risk }
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.title < rhs.title
        }
    }
}
