import AppKit
import Combine
import Foundation
import Network

@MainActor
final class ResetMonitor: ObservableObject {
    @Published private(set) var records: [ResetRecord] = []
    @Published private(set) var isChecking = false
    @Published private(set) var lastSuccessfulCheck: Date?
    @Published private(set) var sourceCheckedAt: Date?
    @Published private(set) var sourceIsFresh = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var manualConfirmationErrorMessage: String?
    @Published private(set) var readStateErrorMessage: String?
    @Published private(set) var manualTimerRestartedAt: Date?
    @Published private(set) var hasNewPreannouncement = false
    private(set) var pendingAnnouncements: [ResetAnnouncement] = []
    var unreadCount: Int { records.filter(\.isUnread).count }
    var awayUnreadCount: Int { records.filter { $0.isUnread && $0.occurredWhileAway }.count }
    var onChange: (() -> Void)?
    var onNotify: (([ResetRecord]) -> Void)?
    var onCatchUpNotify: (([ResetRecord]) -> Void)?

    private let fetchSnapshot: () async throws -> NextResetSnapshot
    private let store: ResetLedgerStoring
    private let now: () -> Date
    private let idleSeconds: () -> TimeInterval
    private let minimumRefreshInterval: TimeInterval
    private var ledger = ResetLedger()
    private var storageLoadFailed = false
    private var timer: Timer?
    private var deferredRefresh: Timer?
    private var networkWasReachable: Bool?
    private var task: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pendingCatchUp = true
    // A power wake can precede the screen unlock. Neither event by itself
    // makes a locked, sleeping or inactive session ready for a banner.
    enum AwayReason: Hashable { case sleep, lock, session }
    private var awayReasons: Set<AwayReason> = []
    // Only a check started after returning can finish the summary. A response
    // already in flight at unlock must join the queue, not split the batch.
    private var wakeAfterGeneration: Int?
    private var lastAttempt: Date?
    private var refreshQueued = false
    private var isStarted = false
    private var generation = 0

    convenience init(stateURL: URL? = nil) {
        let defaultURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexNotch", isDirectory: true)
            .appendingPathComponent("reset-announcements.json")
        let client = NextResetClient()
        self.init(store: ResetLedgerStore(url: stateURL ?? defaultURL), fetchSnapshot: { try await client.fetch() })
    }

    init(store: ResetLedgerStoring,
         fetchSnapshot: @escaping () async throws -> NextResetSnapshot,
         now: @escaping () -> Date = Date.init,
         idleSeconds: @escaping () -> TimeInterval = ResetMonitor.inputIdleSeconds,
         minimumRefreshInterval: TimeInterval = 60) {
        self.store = store
        self.fetchSnapshot = fetchSnapshot
        self.now = now
        self.idleSeconds = idleSeconds
        self.minimumRefreshInterval = minimumRefreshInterval
        do { ledger = try store.load() ?? ResetLedger() }
        catch {
            storageLoadFailed = true
            errorMessage = "无法读取本地公告记录，已保留原文件。请检查文件权限后重新打开应用。"
        }
        publishLedger()
    }

    nonisolated static func inputIdleSeconds() -> TimeInterval {
        // kCGAnyInputEventType is the all-bits-set C macro. A null event
        // measures something entirely different from keyboard/mouse inactivity.
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.setAway(.sleep, true) }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.setAway(.session, true) }
        observe(workspace, NSWorkspace.didWakeNotification) {
            $0.checkSessionBeforeWake()
            $0.setAway(.sleep, false)
        }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) {
            $0.checkSessionBeforeWake()
            $0.setAway(.session, false)
        }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.setAway(.lock, true) }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.setAway(.lock, false) }
        checkSessionBeforeWake()
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let reachable = path.status == .satisfied
                let previous = self.networkWasReachable
                self.networkWasReachable = reachable
                if reachable {
                    if previous == false {
                        self.pendingCatchUp = true
                        self.refresh()
                    }
                } else {
                    self.pendingCatchUp = true
                    self.sourceIsFresh = false
                    self.errorMessage = "网络未连接；恢复后会补查公告。"
                    self.onChange?()
                }
            }
        }
        network.start(queue: DispatchQueue(label: "CodexNotch.ResetNetwork"))
        pathMonitor = network
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        isStarted = false
        timer?.invalidate()
        timer = nil
        deferredRefresh?.invalidate()
        deferredRefresh = nil
        networkWasReachable = nil
        generation += 1
        task?.cancel()
        task = nil
        isChecking = false
        pathMonitor?.cancel()
        pathMonitor = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        pendingCatchUp = true
        awayReasons.removeAll()
        wakeAfterGeneration = nil
        refreshQueued = false
    }

    func refresh() {
        guard !storageLoadFailed else { return }
        guard task == nil else { refreshQueued = true; return }
        let checkTime = now()
        if let lastAttempt, checkTime.timeIntervalSince(lastAttempt) < minimumRefreshInterval {
            if deferredRefresh == nil {
                let delay = max(1, minimumRefreshInterval - checkTime.timeIntervalSince(lastAttempt))
                deferredRefresh = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        self?.deferredRefresh = nil
                        self?.refresh()
                    }
                }
            }
            return
        }
        deferredRefresh?.invalidate()
        deferredRefresh = nil
        lastAttempt = checkTime
        isChecking = true
        onChange?()
        generation += 1
        let requestGeneration = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.fetchSnapshot()
                try Task.checkCancellation()
                guard self.generation == requestGeneration else { return }
                self.accept(snapshot)
            } catch is CancellationError {
                // Stop/sleep never turns an interrupted request into a completed check.
            } catch {
                guard self.generation == requestGeneration else { return }
                self.pendingCatchUp = true
                self.sourceIsFresh = false
                self.errorMessage = "公告检查失败：\(error.localizedDescription) 下次将继续补查。"
            }
            guard self.generation == requestGeneration else { return }
            self.isChecking = false
            self.task = nil
            self.onChange?()
            if self.refreshQueued {
                self.refreshQueued = false
                self.refresh()
            }
        }
    }

    var canMarkAllRead: Bool {
        !storageLoadFailed && ledger.records.contains { $0.isUnread || $0.occurredWhileAway }
    }

    func markRead(id: String) {
        guard !storageLoadFailed,
              ledger.records.contains(where: { $0.id == id && ($0.isUnread || $0.occurredWhileAway) }) else { return }
        var candidate = ledger
        candidate.markRead(id: id)
        _ = saveReadState(candidate)
    }

    @discardableResult
    func markAllRead() -> Bool {
        guard !storageLoadFailed else {
            readStateErrorMessage = "无法读取本地公告记录，已读状态未改变。请重新打开应用后重试。"
            onChange?()
            return false
        }
        var candidate = ledger
        guard candidate.markAllRead() else { return false }
        return saveReadState(candidate)
    }

    func clearReadStateError() { readStateErrorMessage = nil }

    private func saveReadState(_ candidate: ResetLedger) -> Bool {
        do {
            // Save and publish synchronously on MainActor. A refresh response
            // subsequently merges into this ledger, preserving future updates.
            try store.save(candidate)
            ledger = candidate
            readStateErrorMessage = nil
            publishLedger()
            return true
        } catch {
            readStateErrorMessage = "已读状态未能保存，公告仍保留为未读。请稍后重试。"
            onChange?()
            return false
        }
    }

    func canConfirmResetManually(id: String) -> Bool {
        !storageLoadFailed && ledger.canConfirmResetManually(id: id)
    }

    func canDismissPreviewManually(id: String) -> Bool {
        !storageLoadFailed && ledger.canDismissPreviewManually(id: id)
    }

    @discardableResult
    func dismissPreviewManually(id: String) -> Bool {
        guard !storageLoadFailed else {
            manualConfirmationErrorMessage = "无法读取本地公告记录，收起操作未保存。请重新打开应用后重试。"
            onChange?()
            return false
        }
        var candidate = ledger
        guard candidate.dismissPreviewManually(id: id, at: now()) else { return false }
        return saveLocalManualChange(candidate,
            failureMessage: "收起预告未能保存，首页预告未改变。请稍后重试。")
    }

    @discardableResult
    func undoManualPreviewDismissal(id: String) -> Bool {
        guard !storageLoadFailed else {
            manualConfirmationErrorMessage = "无法读取本地公告记录，恢复操作未保存。请重新打开应用后重试。"
            onChange?()
            return false
        }
        var candidate = ledger
        guard candidate.undoManualPreviewDismissal(id: id) else { return false }
        return saveLocalManualChange(candidate,
            failureMessage: "恢复预告未能保存，仍保留收起状态。请稍后重试。")
    }

    @discardableResult
    func confirmResetManually(id: String) -> Bool {
        guard !storageLoadFailed else {
            manualConfirmationErrorMessage = "无法读取本地公告记录，人工确认未保存。请重新打开应用后重试。"
            onChange?()
            return false
        }
        var candidate = ledger
        guard candidate.confirmResetManually(id: id, at: now()) else { return false }
        return saveLocalManualChange(candidate,
            failureMessage: "人工确认未能保存，预告和重置计时未改变。请稍后重试。")
    }

    @discardableResult
    func undoManualResetConfirmation(id: String) -> Bool {
        guard !storageLoadFailed else { return false }
        var candidate = ledger
        guard candidate.undoManualResetConfirmation(id: id) else { return false }
        return saveLocalManualChange(candidate,
            failureMessage: "撤销未能保存，仍保留原来的人工确认。请稍后重试。")
    }

    /// Restart only the elapsed timer. This is not an announcement completion
    /// and does not redeem a credit or otherwise change account usage.
    @discardableResult
    func restartResetTimerManually() -> Bool {
        guard !storageLoadFailed else {
            manualConfirmationErrorMessage = "无法读取本地公告记录，重新计时未保存。请重新打开应用后重试。"
            onChange?()
            return false
        }
        var candidate = ledger
        guard candidate.restartResetTimerManually(at: now()) else {
            manualConfirmationErrorMessage = "当前时间无效，重置计时未改变。请检查系统时间后重试。"
            onChange?()
            return false
        }
        return saveLocalManualChange(candidate,
            failureMessage: "重新计时未能保存，仍保留原来的重置计时。请稍后重试。")
    }

    func clearManualConfirmationError() {
        manualConfirmationErrorMessage = nil
    }

    private func saveLocalManualChange(_ candidate: ResetLedger, failureMessage: String) -> Bool {
        do {
            // No suspension occurs between copying the latest ledger, atomic
            // persistence and publishing. A response in flight ingests into the
            // then-current ledger on MainActor and cannot overwrite this edit.
            try store.save(candidate)
            ledger = candidate
            manualConfirmationErrorMessage = nil
            publishLedger()
            return true
        } catch {
            manualConfirmationErrorMessage = failureMessage
            onChange?()
            return false
        }
    }

    private func accept(_ snapshot: NextResetSnapshot) {
        // Input idle time is retained solely for schema-one history. Someone
        // watching a video for five minutes still wants to receive notifications.
        let unavailable = !awayReasons.isEmpty || wakeAfterGeneration == generation
        let catchUp = wakeAfterGeneration != nil || ledger.deferredNotificationIDs?.isEmpty == false
        let wasAway = pendingCatchUp || unavailable || catchUp || idleSeconds() >= 300
        var candidate = ledger
        let changes = candidate.ingest(snapshot, at: now(), occurredWhileAway: wasAway)
        var summary: [ResetRecord] = []
        if unavailable || catchUp {
            let ids = Set(candidate.deferredNotificationIDs ?? []).union(changes.map(\.id))
            if unavailable {
                candidate.deferredNotificationIDs = ids.isEmpty ? nil : ids.sorted()
            } else {
                // Resolve IDs against the latest saved content, including any
                // revisions that arrived between locking and unlocking.
                summary = candidate.records.filter {
                    ids.contains($0.id) && $0.manualCompletedAt == nil && $0.manualDismissedAt == nil
                }
                candidate.deferredNotificationIDs = nil
            }
        }
        let sendLive = !unavailable && !catchUp && !pendingCatchUp && !changes.isEmpty
        let previousPending = ledger.pendingAnnouncements
        let foundNewPreannouncement = candidate.pendingAnnouncements.contains { incoming in
            !previousPending.contains { ResetPendingAnnouncements.sameIdentity($0, incoming) }
        }
        do {
            try store.save(candidate)
            ledger = candidate
            pendingCatchUp = false
            if !unavailable { wakeAfterGeneration = nil }
            hasNewPreannouncement = foundNewPreannouncement
            // Provider review diagnostics do not make a successfully saved interface check fail.
            errorMessage = nil
            publishLedger()
            if !summary.isEmpty { onCatchUpNotify?(summary) }
            if sendLive { onNotify?(changes) }
        } catch {
            pendingCatchUp = true
            sourceIsFresh = false
            errorMessage = "公告记录未能保存；本次检查未完成，下次会重新补查。"
        }
    }

    private func publishLedger() {
        records = ledger.records
        pendingAnnouncements = ledger.pendingAnnouncements
        manualTimerRestartedAt = ledger.manualTimerRestartedAt
        lastSuccessfulCheck = ledger.lastSuccessfulCheck
        sourceCheckedAt = ledger.sourceCheckedAt
        sourceIsFresh = ledger.sourceIsFresh && ledger.sourceCheckedAt.map { now().timeIntervalSince($0) <= 45 * 60 } == true
        onChange?()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (ResetMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }
        }
        observers.append((center, token))
    }

    private func checkSessionBeforeWake() {
        // Also cover launch during an existing lock and a wake that arrives
        // before the distributed lock event. Do not infer unlock from a missing key.
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return }
        if session["CGSSessionScreenIsLocked"] as? Bool == true { setAway(.lock, true) }
        if session[kCGSessionOnConsoleKey as String] as? Bool == false { setAway(.session, true) }
    }

    func setAway(_ reason: AwayReason, _ away: Bool) {
        if away {
            awayReasons.insert(reason)
        } else if awayReasons.remove(reason) != nil && awayReasons.isEmpty {
            // A failed fetch/save leaves both the queue and this request intact.
            wakeAfterGeneration = generation
            refresh()
        }
    }
}
