import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

enum ResetReminderPreferences {
    static let launchAtLoginKey = "resetReminder.launchAtLogin"
    static let notificationStatusKey = "resetReminder.notificationStatus"
    static let loginStatusKey = "resetReminder.loginStatus"
    static let notificationAction = Notification.Name("ResetReminder.notificationAction")
    static let loginAction = Notification.Name("ResetReminder.loginAction")
    static let showAction = Notification.Name("ResetReminder.showAction")
    static let showSummaryAction = Notification.Name("ResetReminder.showSummaryAction")
}

enum ResetNotificationText {
    static func announcement(from records: [ResetRecord], now: Date, pending: [ResetAnnouncement]? = nil) -> ResetAnnouncement? {
        if let newestPending = pending?.reversed().first(where: { announcement in
            records.contains { $0.announcement.id == announcement.id }
        }) {
            return newestPending
        }
        return ResetAnnouncementSummary.select(from: records, now: now)
            ?? records.max(by: {
                ($0.announcement.announcedAt ?? .distantPast) < ($1.announcement.announcedAt ?? .distantPast)
            })?.announcement
    }

    /// A completion or cancellation must not be hidden behind a second pending post.
    /// At most one terminal and one actionable update create separate notifications.
    static func notificationAnnouncements(from records: [ResetRecord], now: Date,
                                          pending: [ResetAnnouncement]) -> [ResetAnnouncement] {
        let terminal = records.map(\.announcement)
            .filter(ResetAnnouncementSummary.isTerminal)
            .max { ($0.announcedAt ?? .distantPast) < ($1.announcedAt ?? .distantPast) }
        let other = announcement(from: records.filter { !ResetAnnouncementSummary.isTerminal($0.announcement) },
                                 now: now, pending: pending)
        return [terminal, other].compactMap { $0 }
    }

    /// Count public posts, not resets received by the account. Only a preview
    /// in this batch that is still pending may contribute a countdown.
    static func catchUpSummary(from records: [ResetRecord], now: Date = .now,
                               pending: [ResetAnnouncement]? = nil) -> (title: String, body: String)? {
        guard !records.isEmpty else { return nil }
        let previews = (pending ?? ResetPendingAnnouncements.pending(from: records)).filter { preview in
            records.contains { ResetPendingAnnouncements.sameIdentity($0.announcement, preview) }
        }
        enum Category: String, CaseIterable {
            case preview = "重置预告", rollout = "发放公告", completion = "完成公告"
            case cancellation = "取消公告", other = "其他公告"
        }
        var counts: [Category: Int] = [:]
        for record in records {
            let post = record.announcement
            let category: Category
            switch post.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "rolling_out": category = .rollout
            case "completed", "confirmed", "propagated": category = .completion
            case "cancelled", "canceled": category = .cancellation
            default:
                category = previews.contains { ResetPendingAnnouncements.sameIdentity($0, post) } ? .preview : .other
            }
            counts[category, default: 0] += 1
        }
        var body = Category.allCases.compactMap { category in
            counts[category].map { "\(category.rawValue) \($0) 条" }
        }.joined(separator: "、")
        let timed = previews.compactMap { post -> (post: ResetAnnouncement, deadline: Date)? in
            guard let deadline = ResetScheduleTiming.phase(for: post, now: now)?.countdownDeadline else { return nil }
            return (post, deadline)
        }
        if let first = timed.min(by: { $0.deadline < $1.deadline })?.post {
            let countdown = ResetAnnouncementSummary.countdownText(for: first, now: now, language: .chinese)
            let estimate = ResetScheduleTiming.target(for: first)?.isDateBoundaryEstimate == true
            body += "\n" + (timed.count > 1 ? "最近一条预告 · " : "") + countdown
            if estimate { body += "（日期估算）" }
        } else if !previews.isEmpty && previews.allSatisfy({ $0.scheduledFor == nil }) {
            body += "\n预告时间待公布"
        }
        return ("你离开期间有 \(records.count) 条重置动态", body + "。点击查看详情。")
    }

    static func body(announcement: ResetAnnouncement, now: Date, count: Int) -> String {
        var lines: [String] = []
        let normalizedStatus = announcement.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalizedStatus == "rolling_out" {
            lines.append("官方已开始发放重置福利")
            lines.append(announcement.title)
        } else if ["completed", "confirmed", "propagated"].contains(normalizedStatus) {
            lines.append("来源已确认重置完成")
            lines.append(announcement.title)
        } else if ["cancelled", "canceled"].contains(normalizedStatus) {
            lines.append("来源已取消这次重置")
            lines.append(announcement.title)
        } else if let phase = ResetScheduleTiming.phase(for: announcement, now: now) {
            if phase == .afterDate {
                lines.append("预告日已过 · 等待确认")
                lines.append(ResetScheduleTiming.losAngelesNotificationTimeText(now, language: .chinese))
            } else {
                if phase.countdownDeadline != nil {
                    lines.append(ResetAnnouncementSummary.countdownText(for: announcement, now: now, language: .chinese))
                }
                if let risk = ResetScheduleTiming.quotaRiskText(for: announcement, now: now, language: .chinese) {
                    lines.append(risk)
                }
                lines.append(ResetScheduleTiming.targetText(for: announcement, now: now, language: .chinese))
                if let beijingWeekday = ResetScheduleTiming.beijingWeekdayText(for: announcement, now: now, language: .chinese) {
                    lines.append(beijingWeekday)
                }
            }
            if phase == .afterExact {
                lines.append("预计时间已过，执行状态请查看公告")
            }
            if phase != .afterDate && ResetScheduleTiming.target(for: announcement)?.isDateBoundaryEstimate == true {
                lines.append(ResetScheduleTiming.losAngelesNotificationTimeText(now, language: .chinese))
            }
            lines.append(announcement.title)
        } else {
            lines.append("重置时间待公布，暂时无法计算倒计时")
            lines.append(announcement.title)
        }
        if count > 1 { lines.append("共 \(count) 条更新，点击查看") }
        lines.append("来源：公开重置公告；点击查看原帖")
        return lines.joined(separator: "\n")
    }
}

enum ResetNotificationRequest {
    private static let testID = "reset-reminder-test"

    static func make(title: String, body: String, testToken: String? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "nextreset-announcements"
        if let testToken {
            // Reusing a delivered identifier can silently replace the old
            // history item instead of presenting the next banner.
            return UNNotificationRequest(identifier: "\(testID)-\(testToken)", content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false))
        }
        return UNNotificationRequest(identifier: "reset-\(UUID().uuidString)", content: content, trigger: nil)
    }

    static func matchesTest(_ request: UNNotificationRequest, token: String) -> Bool {
        request.identifier == "\(testID)-\(token)"
    }

    static func isTestID(_ identifier: String) -> Bool {
        identifier == testID || identifier.hasPrefix(testID + "-")
    }
}

@MainActor
final class ResetExperienceCoordinator: NSObject, UNUserNotificationCenterDelegate {
    let monitor: ResetMonitor
    private let announcementNavigation = ResetAnnouncementsNavigation()
    var onStatusChange: ((String, String?, [ResetAnnouncement], [ResetRecord], Date?) -> Void)?
    var onShowSummary: (() -> Void)?
    private let notificationCenter = UNUserNotificationCenter.current()
    private var latestTestToken: String?
    private var detailWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []

    override init() {
        // Only public announcements and local read flags go into this file.
        // No account data, tokens, or quota responses are persisted here.
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stateURL = documents.appendingPathComponent("Codex/QuotaReminderState/announcements.json")
        monitor = ResetMonitor(stateURL: stateURL)
        super.init()
    }

    func start() {
        notificationCenter.delegate = self
        monitor.onChange = { [weak self] in self?.publishStatus() }
        monitor.onNotify = { [weak self] records in self?.notify(records) }
        monitor.onCatchUpNotify = { [weak self] records in
            guard let self, let summary = ResetNotificationText.catchUpSummary(
                from: records, pending: self.monitor.pendingAnnouncements
            ) else { return }
            self.sendNotification(title: summary.title, body: summary.body)
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: ResetReminderPreferences.notificationAction, object: nil, queue: .main
        ) { [weak self] notification in
            let test = notification.userInfo?["test"] as? Bool ?? false
            Task { @MainActor in await self?.configureNotifications(sendTest: test) }
        })
        observers.append(center.addObserver(
            forName: ResetReminderPreferences.loginAction, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.configureLoginItem() }
        })
        observers.append(center.addObserver(
            forName: ResetReminderPreferences.showAction, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.showAnnouncements() }
        })
        observers.append(center.addObserver(
            forName: ResetReminderPreferences.showSummaryAction, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.onShowSummary?() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == Bundle.main.bundleIdentifier else { return }
            Task { @MainActor in await self?.updateNotificationStatus() }
        })
        publishStatus()
        monitor.start()
        configureLoginItem()
        // Opt-in launch check for testing native banners without a screen-sharing
        // UI session. An ordinary launch never schedules a test.
        let testOnLaunch = CommandLine.arguments.contains("--test-reset-notification")
        Task { await configureNotifications(sendTest: testOnLaunch) }
    }

    func stop() {
        monitor.stop()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    func showAnnouncements() {
        if detailWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 670),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "重置公告 · 额度提醒"
            window.minSize = NSSize(width: 640, height: 600)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ResetAnnouncementsView(
                monitor: monitor, navigation: announcementNavigation
            ))
            window.center()
            detailWindow = window
        }
        guard let window = detailWindow else { return }
        Self.presentOnActiveSpace(window)
        // Opening the window itself must not mark any announcement read.
    }

    /// The app is an accessory behind a non-activating panel, so macOS may
    /// refuse to activate it or to switch to the Space where the window was
    /// first opened. Bring the history window to the current Space instead,
    /// restore it from the Dock, and order it in even if activation is declined.
    static let historyWindowBehavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    static func presentOnActiveSpace(_ window: NSWindow) {
        window.collectionBehavior.insert(historyWindowBehavior)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func showUndatedAnnouncements() {
        announcementNavigation.showUndatedAnnouncements()
        showAnnouncements()
    }

    /// Account receipt is a local presentation signal, never a public announcement
    /// or a reason to acknowledge, notify, or complete any ledger record.
    func updateAccountReceipt(_ receipt: AccountResetReceipt?) {
        announcementNavigation.updateAccountReceipt(receipt)
    }

    private func publishStatus() {
        let pending = monitor.pendingAnnouncements
        let language = AppLanguage.fromStoredValue(UserDefaults.standard.string(forKey: AppLanguage.storageKey))
        let status = ResetCheckPresentation.homeStatusText(
            isChecking: monitor.isChecking, errorMessage: monitor.errorMessage,
            lastSuccessfulCheck: monitor.lastSuccessfulCheck, language: language
        )
        let errorText = ResetCheckPresentation.homeErrorText(
            isChecking: monitor.isChecking, errorMessage: monitor.errorMessage, language: language
        )
        onStatusChange?(status, errorText, pending, monitor.records, monitor.manualTimerRestartedAt)
    }

    private func notify(_ records: [ResetRecord]) {
        let now = Date.now
        let announcements = ResetNotificationText.notificationAnnouncements(
            from: records, now: now, pending: monitor.pendingAnnouncements
        )
        for announcement in announcements {
            let title: String
            if ResetAnnouncementSummary.isTerminal(announcement) {
                title = "重置公告已更新"
            } else {
                title = records.count == 1 ? "重置预告有更新" : "有 \(records.count) 条重置动态"
            }
            let body = ResetNotificationText.body(announcement: announcement, now: now, count: records.count)
            sendNotification(title: title, body: body)
        }
    }

    private func sendNotification(title: String, body: String, isTest: Bool = false) {
        let token = isTest ? UUID().uuidString : nil
        if let token { latestTestToken = token }
        let request = ResetNotificationRequest.make(title: title, body: body, testToken: token)
        notificationCenter.add(request) { [weak self] error in
            guard error != nil || token != nil else { return }
            Task { @MainActor in
                guard let self, token == nil || self.latestTestToken == token else { return }
                if error != nil {
                    let status = isTest ? "测试通知提交失败" : "弹出通知未送达，公告已保留在窗口"
                    UserDefaults.standard.set(status, forKey: ResetReminderPreferences.notificationStatusKey)
                } else if let token {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    let delivered = await self.notificationCenter.deliveredNotifications()
                    guard self.latestTestToken == token else { return }
                    let confirmed = delivered.contains { ResetNotificationRequest.matchesTest($0.request, token: token) }
                    UserDefaults.standard.set(
                        confirmed ? "测试已送达系统通知中心" : "测试已提交，暂未在通知中心确认",
                        forKey: ResetReminderPreferences.notificationStatusKey
                    )
                }
            }
        }
    }

    private func configureNotifications(sendTest: Bool) async {
        let settings = await notificationCenter.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
        }
        await updateNotificationStatus()
        guard sendTest else { return }
        let current = await notificationCenter.notificationSettings()
        guard current.authorizationStatus == .authorized || current.authorizationStatus == .provisional else {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        // Only replace our own previous test cards. Leave real notices alone.
        let oldTests = await notificationCenter.deliveredNotifications()
            .map(\.request.identifier).filter(ResetNotificationRequest.isTestID)
        if !oldTests.isEmpty { notificationCenter.removeDeliveredNotifications(withIdentifiers: oldTests) }
        sendNotification(title: "【测试】额度提醒已连接",
                         body: "收到这条通知，说明系统通知已送达。点击可查看重置动态。",
                         isTest: true)
    }

    private func updateNotificationStatus() async {
        let settings = await notificationCenter.notificationSettings()
        let status: String
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            status = settings.alertSetting == .enabled
                ? "系统通知已允许" : "通知已允许，横幅需在系统设置中开启"
        case .denied: status = "系统通知尚未允许 · 公告记录仍会保留在应用内"
        case .notDetermined: status = "等待系统通知授权"
        default: status = "请检查系统通知设置"
        }
        UserDefaults.standard.set(status, forKey: ResetReminderPreferences.notificationStatusKey)
    }

    private func configureLoginItem() {
        let enabled = UserDefaults.standard.bool(forKey: ResetReminderPreferences.launchAtLoginKey)
        do {
            if enabled, [.notRegistered, .notFound].contains(SMAppService.mainApp.status) {
                try SMAppService.mainApp.register()
            } else if !enabled, [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) {
                try SMAppService.mainApp.unregister()
            }
            let status: String
            switch SMAppService.mainApp.status {
            case .enabled: status = "登录后自动启动已开启"
            case .requiresApproval: status = "请在系统「登录项」中允许自动启动"
            case .notRegistered: status = "登录后自动启动已关闭"
            default: status = "自动启动暂不可用，请保留应用所在位置"
            }
            UserDefaults.standard.set(status, forKey: ResetReminderPreferences.loginStatusKey)
        } catch {
            UserDefaults.standard.set("自动启动设置未完成，可在系统「登录项」中添加本应用", forKey: ResetReminderPreferences.loginStatusKey)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.showAnnouncements()
            completionHandler()
        }
    }
}

struct ResetReminderSettingsView: View {
    @AppStorage(ResetReminderPreferences.launchAtLoginKey) private var launchAtLogin = true
    @AppStorage(ResetReminderPreferences.notificationStatusKey) private var notificationStatus = "正在检查通知设置…"
    @AppStorage(ResetReminderPreferences.loginStatusKey) private var loginStatus = "正在检查自动启动…"

    var body: some View {
        Section("重置公告提醒") {
            Text("每 2 分钟检查一次公告。唤醒或解锁后，离开期间的更新合并为一条提醒。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("查看倒计时") { NotificationCenter.default.post(name: ResetReminderPreferences.showSummaryAction, object: nil) }
                Button("查看公告") { NotificationCenter.default.post(name: ResetReminderPreferences.showAction, object: nil) }
                Button("测试通知") {
                    NotificationCenter.default.post(name: ResetReminderPreferences.notificationAction, object: nil, userInfo: ["test": true])
                }
            }
            Text(notificationStatus).font(.caption).foregroundStyle(.secondary)
            Toggle("登录后自动启动", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, _ in
                    NotificationCenter.default.post(name: ResetReminderPreferences.loginAction, object: nil)
                }
            Text(loginStatus).font(.caption).foregroundStyle(.secondary)
            Text("窗口收起／恢复：⌥⌘N。退出应用会暂停检查。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
