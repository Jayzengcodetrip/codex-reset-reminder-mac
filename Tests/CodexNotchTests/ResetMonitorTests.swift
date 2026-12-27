import Foundation
import XCTest
@testable import CodexNotch

@MainActor
final class ResetMonitorTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAwakeNewAnnouncementNotifiesOnceAndAcknowledgementSurvivesRestart() async throws {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = makeMonitor(store: store) { posts }
        var notifications: [[ResetRecord]] = []
        monitor.onNotify = { notifications.append($0) }
        monitor.onCatchUpNotify = { _ in XCTFail("First launch and ordinary checks must not send a catch-up") }
        await refresh(monitor)
        XCTAssertTrue(notifications.isEmpty)
        posts.append(announcement("new"))
        await refresh(monitor)
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(monitor.unreadCount, 1)
        XCTAssertEqual(monitor.awayUnreadCount, 0)
        await refresh(monitor)
        XCTAssertEqual(notifications.count, 1)
        monitor.markRead(id: "new")
        let restarted = makeMonitor(store: store) { posts }
        await refresh(restarted)
        XCTAssertEqual(restarted.unreadCount, 0)
    }

    func testFailedSaveNeverAdvancesInMemoryOrNotifiesAndRetryFindsUpdate() async throws {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        var clock = now
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            NextResetSnapshot(announcements: posts, sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { clock }, idleSeconds: { 0 }, minimumRefreshInterval: 0)
        var notifications = 0
        monitor.onNotify = { _ in notifications += 1 }
        await refresh(monitor)
        let priorCheck = monitor.lastSuccessfulCheck
        store.failSave = true
        clock.addTimeInterval(120)
        posts.append(announcement("new"))
        await refresh(monitor)
        XCTAssertEqual(monitor.records.map(\.id), ["old"])
        XCTAssertEqual(monitor.lastSuccessfulCheck, priorCheck)
        XCTAssertNotNil(monitor.errorMessage)
        XCTAssertEqual(notifications, 0)
        store.failSave = false
        await refresh(monitor)
        XCTAssertEqual(monitor.unreadCount, 1)
        XCTAssertEqual(monitor.awayUnreadCount, 1)
    }

    func testRestartSilentlyCatchesUpAllPostsIncludingLateInsertedOldTimestamp() async {
        let store = MemoryResetStore()
        let monitor = makeMonitor(store: store) { [self.announcement("baseline")] }
        await refresh(monitor)
        var delayed = announcement("late-indexed")
        delayed.announcedAt = now.addingTimeInterval(-86400)
        let restarted = makeMonitor(store: store) { [self.announcement("baseline"), delayed, self.announcement("new")] }
        var notifications = 0
        restarted.onNotify = { _ in notifications += 1 }
        restarted.onCatchUpNotify = { _ in notifications += 1 }
        await refresh(restarted)
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(restarted.awayUnreadCount, 2)
        XCTAssertEqual(restarted.unreadCount, 2)
    }

    func testFetchFailureKeepsLastSuccessfulCheckAndExistingUnread() async {
        let store = MemoryResetStore()
        var fail = false
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            if fail { throw URLError(.notConnectedToInternet) }
            return NextResetSnapshot(announcements: [self.announcement("old")], sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { self.now }, idleSeconds: { 0 }, minimumRefreshInterval: 0)
        await refresh(monitor)
        fail = true
        await refresh(monitor)
        XCTAssertEqual(monitor.lastSuccessfulCheck, now)
        XCTAssertEqual(monitor.records.count, 1)
        XCTAssertFalse(monitor.sourceIsFresh)
        XCTAssertNotNil(monitor.errorMessage)
    }

    func testFailedAcknowledgementDoesNotLoseUnread() async {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = makeMonitor(store: store) { posts }
        await refresh(monitor)
        posts.append(announcement("new"))
        await refresh(monitor)
        store.failSave = true
        monitor.markRead(id: "new")
        XCTAssertEqual(monitor.unreadCount, 1)
        XCTAssertNotNil(monitor.readStateErrorMessage)
        XCTAssertNil(monitor.errorMessage)
    }

    func testDelayedProviderDiagnosticsDoNotBecomeInterfaceFailureOrSuppressNewNotice() async {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            NextResetSnapshot(announcements: posts, sourceCheckedAt: self.now.addingTimeInterval(-86400), sourceIsFresh: false)
        }, now: { self.now }, idleSeconds: { 0 }, minimumRefreshInterval: 0)
        var notifications = 0
        monitor.onNotify = { notifications += $0.count }
        await refresh(monitor)
        XCTAssertNil(monitor.errorMessage)
        XCTAssertEqual(monitor.lastSuccessfulCheck, now)
        XCTAssertFalse(monitor.sourceIsFresh)
        XCTAssertEqual(store.ledger?.sourceIsFresh, false)
        posts.append(announcement("new"))
        await refresh(monitor)
        XCTAssertNil(monitor.errorMessage)
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(monitor.unreadCount, 1)
    }

    func testRefreshBurstWaitsForMinimumSourceInterval() async {
        let store = MemoryResetStore()
        var fetchCount = 0
        var clock = now
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            fetchCount += 1
            return NextResetSnapshot(announcements: [], sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { clock }, idleSeconds: { 0 }, minimumRefreshInterval: 60)
        defer { monitor.stop() }
        await refresh(monitor)
        await refresh(monitor)
        await refresh(monitor)
        XCTAssertEqual(fetchCount, 1)
        clock.addTimeInterval(60)
        await refresh(monitor)
        XCTAssertEqual(fetchCount, 2)
    }

    func testIdleUnlockedMacNotifiesOnceEvenWithLegacyAwayFlag() async {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            NextResetSnapshot(announcements: posts, sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { self.now }, idleSeconds: { 600 }, minimumRefreshInterval: 0)
        var notifications = 0
        monitor.onNotify = { _ in notifications += 1 }
        monitor.onCatchUpNotify = { _ in XCTFail("Inactivity alone is not a sleep cycle") }
        await refresh(monitor)
        posts.append(announcement("new"))
        await refresh(monitor)
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(monitor.awayUnreadCount, 1)
        await refresh(monitor)
        XCTAssertEqual(notifications, 1)
    }

    func testWakeWithoutLockedPollCombinesNewAnnouncementsThenReturnsToLiveDelivery() async {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = makeMonitor(store: store) { posts }
        var batches: [[ResetRecord]] = []
        var live: [String] = []
        monitor.onCatchUpNotify = { batches.append($0) }
        monitor.onNotify = { live.append(contentsOf: $0.map(\.id)) }
        await refresh(monitor)
        monitor.setAway(.sleep, true)
        posts += [announcement("first"), announcement("second")]
        monitor.setAway(.sleep, false)
        await finish(monitor)
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(Set(batches.first?.map(\.id) ?? []), ["first", "second"])
        XCTAssertTrue(live.isEmpty)
        await refresh(monitor)
        posts.append(announcement("live"))
        await refresh(monitor)
        XCTAssertEqual(live, ["live"])
        XCTAssertEqual(batches.count, 1)
    }

    func testWakeWaitsForUnlockAndActiveSessionThenCombinesLatestRevisionWithNewPosts() async throws {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = makeMonitor(store: store) { posts }
        var batches: [[ResetRecord]] = []
        monitor.onCatchUpNotify = { batches.append($0) }
        monitor.onNotify = { _ in XCTFail("A deferred update must not also trigger a live alert") }
        await refresh(monitor)
        monitor.setAway(.lock, true)
        posts.append(announcement("revised"))
        await refresh(monitor)
        XCTAssertEqual(store.ledger?.deferredNotificationIDs, ["revised"])
        monitor.setAway(.session, true)
        monitor.setAway(.sleep, true)
        monitor.setAway(.sleep, false)
        await finish(monitor)
        posts[1].status = "scheduled"
        posts[1].scheduledFor = now.addingTimeInterval(1_800)
        await refresh(monitor)
        monitor.setAway(.lock, false)
        await finish(monitor)
        XCTAssertTrue(batches.isEmpty)
        XCTAssertEqual(store.ledger?.deferredNotificationIDs, ["revised"])

        posts.append(announcement("on-return"))
        monitor.setAway(.session, false)
        await finish(monitor)
        let delivered = try XCTUnwrap(batches.first)
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(Set(delivered.map(\.id)), ["revised", "on-return"])
        XCTAssertEqual(delivered.first { $0.id == "revised" }?.announcement, posts[1])
        XCTAssertTrue(store.ledger?.deferredNotificationIDs?.isEmpty ?? true)
        monitor.setAway(.lock, false)
        await finish(monitor)
        posts[1].sourceURL = URL(string: "https://example.com/post")
        await refresh(monitor)
        XCTAssertEqual(batches.count, 1)
    }

    func testUnlockSaveFailureKeepsQueueAndRetrySendsOnceAfterCommit() async {
        let store = MemoryResetStore()
        var posts = [announcement("old")]
        let monitor = makeMonitor(store: store) { posts }
        var batches: [[String]] = []
        monitor.onNotify = { _ in XCTFail("Unlock retry must remain a single catch-up") }
        monitor.onCatchUpNotify = { batch in
            XCTAssertTrue(store.ledger?.deferredNotificationIDs?.isEmpty ?? true)
            XCTAssertTrue(store.ledger?.records.contains { $0.id == "at-unlock" } == true)
            batches.append(batch.map(\.id))
        }
        await refresh(monitor)
        monitor.setAway(.lock, true)
        posts.append(announcement("queued"))
        await refresh(monitor)
        posts.append(announcement("at-unlock"))
        store.failSave = true
        monitor.setAway(.lock, false)
        await finish(monitor)
        XCTAssertNotNil(monitor.errorMessage)
        XCTAssertTrue(batches.isEmpty)
        XCTAssertEqual(store.ledger?.deferredNotificationIDs, ["queued"])
        XCTAssertFalse(monitor.records.contains { $0.id == "at-unlock" })
        store.failSave = false
        await refresh(monitor)
        XCTAssertNil(monitor.errorMessage)
        XCTAssertEqual(batches.first?.sorted(), ["at-unlock", "queued"])
        await refresh(monitor)
        XCTAssertEqual(batches.count, 1)
    }

    func testFailedWakeFetchKeepsCatchUpIntentEvenWithoutQueuedRecords() async {
        let store = MemoryResetStore()
        var posts = [announcement("baseline")]
        var offline = false
        let monitor = ResetMonitor(store: store, fetchSnapshot: {
            if offline { throw URLError(.notConnectedToInternet) }
            return NextResetSnapshot(announcements: posts, sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { self.now }, idleSeconds: { 0 }, minimumRefreshInterval: 0)
        var batches: [[String]] = []
        monitor.onNotify = { _ in XCTFail("The first successful wake check must use the catch-up route") }
        monitor.onCatchUpNotify = { batches.append($0.map(\.id)) }
        await refresh(monitor)
        monitor.setAway(.sleep, true)
        offline = true
        monitor.setAway(.sleep, false)
        await finish(monitor)
        XCTAssertNotNil(monitor.errorMessage)
        XCTAssertTrue(batches.isEmpty)
        offline = false
        posts.append(announcement("missed"))
        await refresh(monitor)
        await refresh(monitor)
        XCTAssertEqual(batches, [["missed"]])
    }

    func testDeferredIDsSurviveLedgerRoundTripButOldAwayFlagsNeverReplay() async throws {
        let store = MemoryResetStore()
        var preview = announcement("historical")
        preview.status = "scheduled"
        var posts = [preview]
        let monitor = makeMonitor(store: store) { posts }
        monitor.onNotify = { _ in XCTFail("Initial import and lock must stay quiet") }
        monitor.onCatchUpNotify = { _ in XCTFail("Nothing should be dispatched before restart") }
        await refresh(monitor)
        XCTAssertEqual(monitor.awayUnreadCount, 1)
        monitor.setAway(.lock, true)
        posts.append(announcement("queued"))
        await refresh(monitor)
        monitor.stop()

        let data = try JSONEncoder().encode(XCTUnwrap(store.ledger))
        store.ledger = try JSONDecoder().decode(ResetLedger.self, from: data)
        XCTAssertEqual(store.ledger?.deferredNotificationIDs, ["queued"])
        var batches: [[String]] = []
        for _ in 0..<2 {
            let restarted = makeMonitor(store: store) { posts }
            restarted.onNotify = { _ in XCTFail("Relaunch must not replay the archive") }
            restarted.onCatchUpNotify = { batches.append($0.map(\.id)) }
            await refresh(restarted)
            restarted.stop()
        }
        XCTAssertEqual(batches, [["queued"]])
    }

    private func makeMonitor(store: MemoryResetStore, posts: @escaping () -> [ResetAnnouncement]) -> ResetMonitor {
        ResetMonitor(store: store, fetchSnapshot: {
            NextResetSnapshot(announcements: posts(), sourceCheckedAt: self.now, sourceIsFresh: true)
        }, now: { self.now }, idleSeconds: { 0 }, minimumRefreshInterval: 0)
    }
    private func refresh(_ monitor: ResetMonitor) async {
        monitor.refresh()
        await finish(monitor)
    }
    private func finish(_ monitor: ResetMonitor) async {
        for _ in 0..<100 {
            if !monitor.isChecking { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Local fixture refresh did not finish")
    }
    private func announcement(_ id: String) -> ResetAnnouncement {
        ResetAnnouncement(id: id, title: "额度更新", summary: "原帖适用条件", sourceURL: nil,
                          announcedAt: now, scheduledFor: nil, kind: "regular", scope: "unspecified", status: nil)
    }
}

private final class MemoryResetStore: ResetLedgerStoring {
    var ledger: ResetLedger?
    var failSave = false
    func load() throws -> ResetLedger? { ledger }
    func save(_ value: ResetLedger) throws {
        if failSave { throw CocoaError(.fileWriteNoPermission) }
        ledger = value
    }
}
