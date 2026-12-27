import Foundation

/// This ledger contains public source content and acknowledgement state, never account data.
struct ResetLedger: Codable, Equatable {
    var schemaVersion = 1
    var baselineCompleted = false
    /// Optional for schema-one ledgers created before auxiliary delivery sources existed.
    var deliveryEvidenceBaselineCompleted: Bool? = nil
    /// A local elapsed-clock anchor, independent of every announcement's status.
    /// Optional so existing schema-one ledgers continue to decode unchanged.
    var manualTimerRestartedAt: Date? = nil
    /// Only changes actually observed while the session was unavailable. Older
    /// schema-one ledgers have no queue, even if legacy unread flags remain set.
    var deferredNotificationIDs: [String]? = nil
    var records: [ResetRecord] = []
    var versions: [String: [ResetAnnouncement]] = [:]
    var lastSuccessfulCheck: Date?
    var sourceCheckedAt: Date?
    var sourceIsFresh = false
    var pendingAnnouncements: [ResetAnnouncement] {
        ResetPendingAnnouncements.pending(from: records, versions: versions)
    }

    /// Returns changes that may be notified only after the complete candidate ledger is saved.
    mutating func ingest(_ snapshot: NextResetSnapshot, at now: Date, occurredWhileAway: Bool) -> [ResetRecord] {
        let establishingBaseline = !baselineCompleted
        let establishingDeliveryBaseline = deliveryEvidenceBaselineCompleted != true
            && snapshot.announcements.contains { $0.deliveryAt != nil }
        let previousSuccessfulCheck = lastSuccessfulCheck
        var changed: [ResetRecord] = []
        var index = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($0.element.id, $0.offset) })
        // Restore known delivery relations before matching, so a later, delayed
        // preview cannot steal a delivery already assigned to an earlier one.
        let prepared = snapshot.announcements.map { incoming -> ResetAnnouncement in
            guard let existingIndex = index[incoming.id] else { return incoming }
            let prior = records[existingIndex].announcement
            let enriched = preservingDeliveryEvidence(incoming, prior: prior)
            if !enriched.hasSameMaterialContent(as: prior),
               versions[incoming.id, default: []].contains(where: {
                   incoming.hasSameMaterialContent(as: $0) || enriched.hasSameMaterialContent(as: $0)
               }) { return prior }
            return enriched
        }
        // A same-ID schedule correction must replace its old deadline before
        // unique-candidate matching, even when publication times are identical.
        var combined = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.announcement) })
        for announcement in prepared { combined[announcement.id] = announcement }
        let combinedRecords = combined.values.map {
            ResetRecord(id: $0.id, announcement: $0, isUnread: false, occurredWhileAway: false,
                        manualCompletedAt: index[$0.id].flatMap { records[$0].manualCompletedAt },
                        manualDismissedAt: index[$0.id].flatMap { records[$0].manualDismissedAt })
        }
        let manualDates = ResetPendingAnnouncements.manualCompletionDates(records: combinedRecords, versions: versions)
        let dismissalDates = ResetPendingAnnouncements.manualDismissalDates(records: combinedRecords, versions: versions)
        // Official matching remains based exclusively on public announcement evidence.
        let candidates = ResetPendingAnnouncements.pending(from: combined.values.map {
            ResetRecord(id: $0.id, announcement: $0, isUnread: false, occurredWhileAway: false)
        }, versions: versions)
        for announcement in ResetDeliveryEvidence.associate(prepared, pending: candidates) {
            let historicalDelivery = establishingDeliveryBaseline
                && announcement.deliveryAt.map { delivery in
                    previousSuccessfulCheck.map { delivery <= $0 } ?? false
                } == true
            if let existingIndex = index[announcement.id] {
                let prior = records[existingIndex]
                if !announcement.hasSameMaterialContent(as: prior.announcement) {
                    // Stale intermediary caches must not replay a previously seen version.
                    if versions[announcement.id, default: []].contains(where: { announcement.hasSameMaterialContent(as: $0) }) { continue }
                    versions[announcement.id, default: [prior.announcement]].append(announcement)
                    let manualCompletedAt = manualDates[announcement.id] ?? prior.manualCompletedAt
                    let manualDismissedAt = dismissalDates[announcement.id] ?? prior.manualDismissedAt
                    let silentUpdate = manualCompletedAt != nil || manualDismissedAt != nil || historicalDelivery
                        || announcement.supplementsKnownDelivery(prior.announcement)
                    let record = ResetRecord(
                        id: announcement.id, announcement: announcement,
                        isUnread: silentUpdate ? prior.isUnread : true,
                        occurredWhileAway: silentUpdate ? prior.occurredWhileAway
                            : prior.isUnread && prior.occurredWhileAway || occurredWhileAway,
                        manualCompletedAt: manualCompletedAt,
                        manualDismissedAt: manualDismissedAt
                    )
                    records[existingIndex] = record
                    if !silentUpdate { changed.append(record) }
                } else {
                    // Non-material source metadata may improve without replaying a notification.
                    records[existingIndex].announcement = announcement
                    records[existingIndex].manualCompletedAt = manualDates[announcement.id] ?? prior.manualCompletedAt
                    records[existingIndex].manualDismissedAt = dismissalDates[announcement.id] ?? prior.manualDismissedAt
                }
            } else {
                let pending = announcement.status?.lowercased() == "scheduled"
                    || announcement.scheduledFor.map { $0 > now } == true
                let manualCompletedAt = manualDates[announcement.id]
                let manualDismissedAt = dismissalDates[announcement.id]
                let unread = manualCompletedAt == nil && manualDismissedAt == nil && !historicalDelivery && (!establishingBaseline || pending)
                let record = ResetRecord(id: announcement.id, announcement: announcement, isUnread: unread,
                                         occurredWhileAway: unread && occurredWhileAway,
                                         manualCompletedAt: manualCompletedAt,
                                         manualDismissedAt: manualDismissedAt)
                index[announcement.id] = records.count
                records.append(record)
                versions[announcement.id] = [announcement]
                if unread && !establishingBaseline { changed.append(record) }
            }
        }
        sortByPublicationDate()
        baselineCompleted = true
        // Failed/unavailable auxiliary sources must not consume their first-run baseline.
        if establishingDeliveryBaseline { deliveryEvidenceBaselineCompleted = true }
        lastSuccessfulCheck = now
        sourceCheckedAt = snapshot.sourceCheckedAt
        sourceIsFresh = snapshot.sourceIsFresh
        return changed
    }

    func canConfirmResetManually(id: String) -> Bool {
        let matching = ResetPendingAnnouncements.matchingRecordIDs(for: id, records: records, versions: versions)
        guard !matching.isEmpty,
              !records.contains(where: { matching.contains($0.id)
                  && ($0.manualCompletedAt != nil || $0.manualDismissedAt != nil || ResetPendingAnnouncements.isTerminal($0.announcement)) }),
              pendingAnnouncements.contains(where: { matching.contains($0.id) }) else { return false }
        return true
    }

    func canDismissPreviewManually(id: String) -> Bool {
        canConfirmResetManually(id: id)
    }

    /// Hides only this original post's home preview. Official content, elapsed
    /// reset timers and history remain completely untouched.
    @discardableResult
    mutating func dismissPreviewManually(id: String, at time: Date) -> Bool {
        guard time.timeIntervalSince1970.isFinite, time.timeIntervalSince1970 > 0,
              canDismissPreviewManually(id: id) else { return false }
        let matching = ResetPendingAnnouncements.matchingRecordIDs(for: id, records: records, versions: versions)
        for index in records.indices where matching.contains(records[index].id) {
            records[index].manualDismissedAt = time
        }
        return true
    }

    /// Restores a manually hidden preview if it has not been officially completed or cancelled.
    @discardableResult
    mutating func undoManualPreviewDismissal(id: String) -> Bool {
        let matching = ResetPendingAnnouncements.matchingRecordIDs(for: id, records: records, versions: versions)
        guard records.contains(where: { matching.contains($0.id) && $0.manualDismissedAt != nil }) else { return false }
        for index in records.indices where matching.contains(records[index].id) {
            records[index].manualDismissedAt = nil
        }
        return true
    }

    /// Ends only this original post's pending reminder. Public content and read
    /// state remain intact, and duplicate clicks never move the elapsed clock.
    @discardableResult
    mutating func confirmResetManually(id: String, at time: Date) -> Bool {
        guard time.timeIntervalSince1970.isFinite, canConfirmResetManually(id: id) else { return false }
        let matching = ResetPendingAnnouncements.matchingRecordIDs(for: id, records: records, versions: versions)
        for index in records.indices where matching.contains(records[index].id) {
            records[index].manualCompletedAt = time
        }
        return true
    }

    /// Undo removes only local confirmation. Existing official completion or
    /// cancellation still governs whether the preview can return.
    @discardableResult
    mutating func undoManualResetConfirmation(id: String) -> Bool {
        let matching = ResetPendingAnnouncements.matchingRecordIDs(for: id, records: records, versions: versions)
        guard records.contains(where: { matching.contains($0.id) && $0.manualCompletedAt != nil }) else { return false }
        for index in records.indices where matching.contains(records[index].id) {
            records[index].manualCompletedAt = nil
        }
        return true
    }

    /// Every explicit click starts a new local clock; it does not confirm or
    /// archive an announcement and never changes public evidence or read state.
    @discardableResult
    mutating func restartResetTimerManually(at time: Date) -> Bool {
        guard time.timeIntervalSince1970.isFinite, time.timeIntervalSince1970 > 0 else { return false }
        manualTimerRestartedAt = time
        return true
    }

    private func preservingDeliveryEvidence(_ incoming: ResetAnnouncement,
                                            prior: ResetAnnouncement) -> ResetAnnouncement {
        var result = incoming
        let cancelled = ["cancelled", "canceled"].contains(
            incoming.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        )
        if result.status == nil { result.status = prior.status }
        if result.deliveryAt == nil, prior.deliveryAt != nil {
            result.deliveryAt = prior.deliveryAt
            result.deliveryKind = prior.deliveryKind
            result.relatedAnnouncementIDs = prior.relatedAnnouncementIDs
            result.completionEvidence = prior.completionEvidence
            if !cancelled {
                result.status = prior.status
                // An unavailable auxiliary response is not a content revision.
                // Keep the full original post and its known delivery scope.
                result.summary = prior.summary
                result.kind = prior.kind
                result.scope = prior.scope
            }
        } else if result.relatedAnnouncementIDs?.isEmpty != false,
                  prior.relatedAnnouncementIDs?.isEmpty == false {
            result.relatedAnnouncementIDs = prior.relatedAnnouncementIDs
            result.completionEvidence = prior.completionEvidence ?? result.completionEvidence
        }
        // The event-relation feed can still succeed while the full-text feed
        // is unavailable. Keep known original text over an editorial snippet.
        if !cancelled, prior.deliveryAt != nil,
           ResetDeliveryEvidence.hasOriginalDeliveryText(prior),
           !ResetDeliveryEvidence.hasOriginalDeliveryText(result) {
            result.summary = prior.summary
            if !ResetDeliveryEvidence.isGeneralDelivery(prior) { result.scope = prior.scope }
        }
        if !cancelled, result.status?.lowercased() == "rolling_out",
           ["completed", "confirmed", "propagated"].contains(prior.status?.lowercased() ?? "") {
            // Losing the event feed does not roll an already completed source
            // post backwards to the full-text feed's weaker delivery stage.
            result.status = prior.status
            result.deliveryAt = prior.deliveryAt ?? result.deliveryAt
        }
        return result
    }

    mutating func markRead(id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].isUnread = false
        records[index].occurredWhileAway = false
        sortByPublicationDate()
    }

    /// Acknowledge the current snapshot only. No completion, timing, source or
    /// history fields change; subsequent feed revisions can become unread again.
    @discardableResult
    mutating func markAllRead() -> Bool {
        var changed = false
        for index in records.indices where records[index].isUnread || records[index].occurredWhileAway {
            records[index].isUnread = false
            records[index].occurredWhileAway = false
            changed = true
        }
        return changed
    }

    /// Unread/away have their own filters. The history must not make an older
    /// announcement look newer merely because its details were supplemented.
    mutating func sortByPublicationDate() {
        records.sort { lhs, rhs in
            let left = lhs.announcement.announcedAt ?? .distantPast
            let right = rhs.announcement.announcedAt ?? .distantPast
            return left == right ? lhs.id > rhs.id : left > right
        }
    }
}

protocol ResetLedgerStoring {
    func load() throws -> ResetLedger?
    func save(_ ledger: ResetLedger) throws
}

struct ResetLedgerStore: ResetLedgerStoring {
    let url: URL

    func load() throws -> ResetLedger? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var ledger = try JSONDecoder().decode(ResetLedger.self, from: Data(contentsOf: url))
        guard ledger.schemaVersion == 1 else { throw NextResetError.invalidSavedState }
        ledger.sortByPublicationDate()
        return ledger
    }

    func save(_ ledger: ResetLedger) throws {
        let data = try JSONEncoder().encode(ledger)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
