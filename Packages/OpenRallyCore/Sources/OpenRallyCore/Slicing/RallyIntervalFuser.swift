import Foundation

/// Per-frame or windowed court-ROI motion energy sample normalized to `[0, 1]`.
public struct MotionEnergySample: Codable, Sendable, Hashable {
    public let timestampSeconds: Double
    public let normalizedEnergy: Double

    public init(timestampSeconds: Double, normalizedEnergy: Double) {
        self.timestampSeconds = timestampSeconds
        self.normalizedEnergy = min(1.0, max(0.0, normalizedEnergy))
    }
}

/// Summary metrics quantifying dead-time reduction for a set of sliced rally intervals.
public struct SlicingStats: Codable, Sendable, Hashable {
    public let totalVideoDurationSeconds: Double
    public let activeDurationSeconds: Double
    public let deadTimeRemovedSeconds: Double
    public let deadTimeRemovedRatio: Double
    public let rallyCount: Int
    public let includedRallyCount: Int

    public init(
        totalVideoDurationSeconds: Double,
        activeDurationSeconds: Double,
        deadTimeRemovedSeconds: Double,
        deadTimeRemovedRatio: Double,
        rallyCount: Int,
        includedRallyCount: Int
    ) {
        self.totalVideoDurationSeconds = totalVideoDurationSeconds
        self.activeDurationSeconds = activeDurationSeconds
        self.deadTimeRemovedSeconds = deadTimeRemovedSeconds
        self.deadTimeRemovedRatio = deadTimeRemovedRatio
        self.rallyCount = rallyCount
        self.includedRallyCount = includedRallyCount
    }
}

/// Output of `RallyIntervalFuser.fuse(...)`.
public struct RallyFusionResult: Codable, Sendable, Hashable {
    public let config: SlicingAblationConfig
    public let intervals: [RallyInterval]
    public let stats: SlicingStats
    public let elapsedMilliseconds: Double

    public init(
        config: SlicingAblationConfig,
        intervals: [RallyInterval],
        stats: SlicingStats,
        elapsedMilliseconds: Double
    ) {
        self.config = config
        self.intervals = intervals
        self.stats = stats
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Multi-signal rally interval generator and fuser with strict ablation filtering and simple inclusion toggling.
public struct RallyIntervalFuser: Sendable {
    public init() {}

    /// Generates, filters, bridges, pads, and clips rally intervals according to `config`.
    public func fuse(
        videoDurationSeconds: Double,
        watchEvents: [WatchPointEvent] = [],
        recordingStartPhoneTimestamp: TimeInterval = 0.0,
        clockOffsetSeconds: Double = 0.0,
        audioHits: [AudioHitEvent] = [],
        motionSamples: [MotionEnergySample] = [],
        ballObservations: [BallObservation] = [],
        config: SlicingAblationConfig
    ) -> RallyFusionResult {
        let clock = ContinuousClock()
        let clampedDuration = max(0.0, videoDurationSeconds)
        var finalIntervals: [RallyInterval] = []

        let elapsed = clock.measure {
            finalIntervals = buildIntervals(
                videoDurationSeconds: clampedDuration,
                watchEvents: watchEvents,
                recordingStartPhoneTimestamp: recordingStartPhoneTimestamp,
                clockOffsetSeconds: clockOffsetSeconds,
                audioHits: audioHits,
                motionSamples: motionSamples,
                ballObservations: ballObservations,
                config: config
            )
        }

        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
        let stats = Self.computeStats(intervals: finalIntervals, videoDurationSeconds: clampedDuration)

        return RallyFusionResult(
            config: config,
            intervals: finalIntervals,
            stats: stats,
            elapsedMilliseconds: elapsedMs
        )
    }

    /// Toggles `isIncluded` for a single rally interval (simple point/rally inclusion control, no trim handles).
    public static func togglingInclusion(
        of rallyID: UUID,
        in intervals: [RallyInterval]
    ) -> [RallyInterval] {
        intervals.map { interval in
            guard interval.id == rallyID else { return interval }
            var copy = interval
            copy.isIncluded.toggle()
            return copy
        }
    }

    /// Explicitly sets `isIncluded` for a single rally interval.
    public static func settingInclusion(
        _ isIncluded: Bool,
        for rallyID: UUID,
        in intervals: [RallyInterval]
    ) -> [RallyInterval] {
        intervals.map { interval in
            guard interval.id == rallyID else { return interval }
            var copy = interval
            copy.isIncluded = isIncluded
            return copy
        }
    }

    /// Computes active duration and dead-time reduction ratio across all included intervals.
    public static func computeStats(
        intervals: [RallyInterval],
        videoDurationSeconds: Double
    ) -> SlicingStats {
        let total = max(0.0, videoDurationSeconds)
        let included = intervals.filter(\.isIncluded)
        let active = min(total, included.reduce(0.0) { $0 + $1.durationSeconds })
        let removed = max(0.0, total - active)
        let ratio = total > 0 ? (removed / total) : 0.0

        return SlicingStats(
            totalVideoDurationSeconds: total,
            activeDurationSeconds: active,
            deadTimeRemovedSeconds: removed,
            deadTimeRemovedRatio: ratio,
            rallyCount: intervals.count,
            includedRallyCount: included.count
        )
    }

    // MARK: - Private Fusion Pipeline

    private struct CandidateInterval {
        var start: Double
        var end: Double
        var confidence: Double
        var signals: Set<SlicingSignal>
        var pointEventID: UUID?
    }

    private struct ActiveWatchMarker {
        let id: UUID
        let videoOffset: Double
    }

    private func buildIntervals(
        videoDurationSeconds: Double,
        watchEvents: [WatchPointEvent],
        recordingStartPhoneTimestamp: TimeInterval,
        clockOffsetSeconds: Double,
        audioHits: [AudioHitEvent],
        motionSamples: [MotionEnergySample],
        ballObservations: [BallObservation],
        config: SlicingAblationConfig
    ) -> [RallyInterval] {
        guard videoDurationSeconds > 0, !config.enabledSignals.isEmpty else {
            return []
        }

        var candidates: [CandidateInterval] = []

        // 1. Audio hit clusters (strictly gated by config).
        if config.enabledSignals.contains(.audioHit) {
            candidates.append(contentsOf: buildAudioCandidates(audioHits: audioHits, config: config))
        }

        // 2. Court-ROI motion energy spans (strictly gated by config).
        if config.enabledSignals.contains(.courtMotion) {
            candidates.append(contentsOf: buildMotionCandidates(motionSamples: motionSamples, config: config))
        }

        // 3. Ball-track activity spans (strictly gated by config).
        if config.enabledSignals.contains(.ballTrack) {
            candidates.append(contentsOf: buildBallCandidates(observations: ballObservations, config: config))
        }

        // Merge continuous-sensor candidates first so Watch markers can anchor onto them cleanly.
        var merged = mergeCandidates(candidates, maxGap: config.maxGapBridgeSeconds)

        // 4. Apple Watch point markers (strictly gated by config).
        if config.enabledSignals.contains(.watchMarker) {
            let markers = resolveActiveWatchMarkers(
                watchEvents: watchEvents,
                recordingStartPhoneTimestamp: recordingStartPhoneTimestamp,
                clockOffsetSeconds: clockOffsetSeconds,
                videoDurationSeconds: videoDurationSeconds
            )
            merged = applyWatchMarkers(
                markers: markers,
                to: merged,
                config: config,
                videoDurationSeconds: videoDurationSeconds
            )
            merged = mergeCandidates(merged, maxGap: config.maxGapBridgeSeconds)
        }

        // 5. Apply pre/post padding and clip to [0, videoDurationSeconds].
        var padded = merged.map { candidate -> CandidateInterval in
            var copy = candidate
            copy.start = max(0.0, candidate.start - config.prePaddingSeconds)
            copy.end = min(videoDurationSeconds, candidate.end + config.postPaddingSeconds)
            return copy
        }

        // 6. Collapse any intervals that overlap after padding.
        padded = mergeCandidates(padded, maxGap: 0.0)

        // 7. Filter by minRallyDurationSeconds and convert to RallyInterval.
        return padded.compactMap { candidate -> RallyInterval? in
            let duration = candidate.end - candidate.start
            guard duration >= config.minRallyDurationSeconds else {
                return nil
            }
            let orderedSignals = SlicingSignal.allCases.filter { candidate.signals.contains($0) }
            return RallyInterval(
                id: UUID(),
                startSeconds: candidate.start,
                endSeconds: candidate.end,
                confidence: min(1.0, max(0.0, candidate.confidence)),
                contributingSignals: orderedSignals,
                pointEventID: candidate.pointEventID,
                isIncluded: true
            )
        }
    }

    private func buildAudioCandidates(
        audioHits: [AudioHitEvent],
        config: SlicingAblationConfig
    ) -> [CandidateInterval] {
        let sorted = audioHits.sorted { $0.timestampSeconds < $1.timestampSeconds }
        guard !sorted.isEmpty else { return [] }

        var clusters: [[AudioHitEvent]] = [[sorted[0]]]
        for hit in sorted.dropFirst() {
            if let last = clusters.last?.last,
               (hit.timestampSeconds - last.timestampSeconds) < config.maxGapBridgeSeconds
            {
                clusters[clusters.count - 1].append(hit)
            } else {
                clusters.append([hit])
            }
        }

        return clusters.compactMap { cluster in
            guard cluster.count >= config.audioMinHitsPerRally,
                  let first = cluster.first,
                  let last = cluster.last
            else {
                return nil
            }
            let meanConf = cluster.map(\.confidence).reduce(0.0, +) / Double(cluster.count)
            return CandidateInterval(
                start: first.timestampSeconds,
                end: last.timestampSeconds,
                confidence: meanConf,
                signals: [.audioHit],
                pointEventID: nil
            )
        }
    }

    private func buildMotionCandidates(
        motionSamples: [MotionEnergySample],
        config: SlicingAblationConfig
    ) -> [CandidateInterval] {
        let active = motionSamples
            .filter { $0.normalizedEnergy >= config.motionEnergyThreshold }
            .sorted { $0.timestampSeconds < $1.timestampSeconds }
        guard !active.isEmpty else { return [] }

        var spans: [[MotionEnergySample]] = [[active[0]]]
        for sample in active.dropFirst() {
            if let last = spans.last?.last,
               (sample.timestampSeconds - last.timestampSeconds) < config.maxGapBridgeSeconds
            {
                spans[spans.count - 1].append(sample)
            } else {
                spans.append([sample])
            }
        }

        return spans.compactMap { span in
            guard let first = span.first, let last = span.last else { return nil }
            let meanEnergy = span.map(\.normalizedEnergy).reduce(0.0, +) / Double(span.count)
            return CandidateInterval(
                start: first.timestampSeconds,
                end: last.timestampSeconds,
                confidence: min(1.0, meanEnergy),
                signals: [.courtMotion],
                pointEventID: nil
            )
        }
    }

    private func buildBallCandidates(
        observations: [BallObservation],
        config: SlicingAblationConfig
    ) -> [CandidateInterval] {
        let valid = observations
            .filter { !$0.isInterpolated && $0.confidence > 0.0 }
            .sorted { $0.timestampSeconds < $1.timestampSeconds }
        guard !valid.isEmpty else { return [] }

        var clusters: [[BallObservation]] = [[valid[0]]]
        for obs in valid.dropFirst() {
            if let last = clusters.last?.last,
               (obs.timestampSeconds - last.timestampSeconds) < config.maxGapBridgeSeconds
            {
                clusters[clusters.count - 1].append(obs)
            } else {
                clusters.append([obs])
            }
        }

        return clusters.compactMap { cluster in
            guard cluster.count >= config.ballMinObservationsPerRally,
                  let first = cluster.first,
                  let last = cluster.last
            else {
                return nil
            }
            let meanConf = cluster.map(\.confidence).reduce(0.0, +) / Double(cluster.count)
            return CandidateInterval(
                start: first.timestampSeconds,
                end: last.timestampSeconds,
                confidence: meanConf,
                signals: [.ballTrack],
                pointEventID: nil
            )
        }
    }

    private func resolveActiveWatchMarkers(
        watchEvents: [WatchPointEvent],
        recordingStartPhoneTimestamp: TimeInterval,
        clockOffsetSeconds: Double,
        videoDurationSeconds: Double
    ) -> [ActiveWatchMarker] {
        let ordered = watchEvents.sorted { lhs, rhs in
            if lhs.sequenceNumber != rhs.sequenceNumber {
                return lhs.sequenceNumber < rhs.sequenceNumber
            }
            return lhs.watchTimestamp < rhs.watchTimestamp
        }

        var active: [ActiveWatchMarker] = []
        for event in ordered {
            if event.isUndo {
                _ = active.popLast()
            } else {
                let phoneTime = event.watchTimestamp + clockOffsetSeconds
                let offset = min(videoDurationSeconds, max(0.0, phoneTime - recordingStartPhoneTimestamp))
                active.append(ActiveWatchMarker(id: event.id, videoOffset: offset))
            }
        }
        return active
    }

    private func applyWatchMarkers(
        markers: [ActiveWatchMarker],
        to existing: [CandidateInterval],
        config: SlicingAblationConfig,
        videoDurationSeconds: Double
    ) -> [CandidateInterval] {
        guard !markers.isEmpty else {
            return existing
        }

        var result = existing
        var previousMarkerEnd = 0.0

        for marker in markers {
            // Look for an existing sensor interval that overlaps or immediately precedes this point tap.
            if let matchIndex = result.lastIndex(where: { candidate in
                candidate.start <= marker.videoOffset + config.postPaddingSeconds
                    && candidate.end >= marker.videoOffset - config.watchDefaultLookbackSeconds
                    && candidate.pointEventID == nil
            }) {
                result[matchIndex].signals.insert(.watchMarker)
                result[matchIndex].pointEventID = marker.id
                result[matchIndex].end = min(
                    videoDurationSeconds,
                    max(result[matchIndex].end, marker.videoOffset)
                )
                result[matchIndex].confidence = min(1.0, result[matchIndex].confidence + 0.2)
                previousMarkerEnd = result[matchIndex].end
            } else {
                // Watch-only mode or sensor miss: synthesize a lookback window ending at the Watch point tap.
                let windowStart = max(previousMarkerEnd, marker.videoOffset - config.watchDefaultLookbackSeconds)
                let windowEnd = min(videoDurationSeconds, max(windowStart, marker.videoOffset))
                result.append(
                    CandidateInterval(
                        start: windowStart,
                        end: windowEnd,
                        confidence: 0.85,
                        signals: [.watchMarker],
                        pointEventID: marker.id
                    )
                )
                previousMarkerEnd = windowEnd
            }
        }

        return result
    }

    private func mergeCandidates(
        _ candidates: [CandidateInterval],
        maxGap: Double
    ) -> [CandidateInterval] {
        guard !candidates.isEmpty else { return [] }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.start != rhs.start {
                return lhs.start < rhs.start
            }
            return lhs.end < rhs.end
        }

        var merged: [CandidateInterval] = [sorted[0]]
        for next in sorted.dropFirst() {
            var current = merged[merged.count - 1]
            let gap = next.start - current.end
            let shouldMerge: Bool
            if maxGap <= 0.0 {
                shouldMerge = gap <= 0.0
            } else {
                shouldMerge = gap < maxGap
            }

            if shouldMerge {
                current.end = max(current.end, next.end)
                current.signals.formUnion(next.signals)
                current.confidence = min(1.0, max(current.confidence, next.confidence) + (current.signals.count > 1 ? 0.05 : 0.0))
                if current.pointEventID == nil {
                    current.pointEventID = next.pointEventID
                }
                merged[merged.count - 1] = current
            } else {
                merged.append(next)
            }
        }
        return merged
    }
}
