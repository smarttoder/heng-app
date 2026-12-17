#if canImport(BackgroundTasks) && os(iOS)
import Foundation
import BackgroundTasks
import UserNotifications
import Security

// MARK: - 晨报调度（PRD F8 / 技术架构）
/// iPhone 侧：起床后 / 首次解锁触发 + BGTaskScheduler 兜底。
/// 流程：HealthKit 快照 → 本地评分 → AI/降级模板 → 本地通知 + 存档。
final class ReportScheduler {

    static let shared = ReportScheduler()

    static let bgTaskID = "com.heng.health.morningReport"

    private var lastReportDate: Date {
        get { UserDefaults.standard.object(forKey: "heng.lastReportDate") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "heng.lastReportDate") }
    }

    private override init() { super.init() }

    // MARK: 注册（App 启动时调用）
    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.bgTaskID, using: nil) { task in
            self.handle(task: task)
        }
    }

    // MARK: 安排下一次（最早 06:30，跟随起床闹钟顺延由本地通知兜底）
    func scheduleNext(after completion: @escaping (Date) -> Void = { _ in }) {
        let request = BGAppRefreshTaskRequest(identifier: Self.bgTaskID)
        request.earliestBeginDate = nextMorning(at: 6 * 3600 + 30 * 60)   // 明晨 06:30
        try? BGTaskScheduler.shared.submit(request)
    }

    private func nextMorning(at secondsFromMidnight: TimeInterval) -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now))!
        return tomorrow.addingTimeInterval(secondsFromMidnight)
    }

    // MARK: 执行
    private func handle(task: BGAppRefreshTask) {
        scheduleNext()                                  // 先续排下一次，保证不缺席
        let work = Task {
            await runIfNeeded(force: false)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    /// 首次解锁触发（scenePhase 变为 active 时调用）；当日已生成则跳过
    @MainActor
    func runIfNeeded(force: Bool = false) async {
        guard force || !Calendar.current.isDate(lastReportDate, inSameDayAs: .now) else { return }
        await generateTodayReport()
    }

    @MainActor
    func generateTodayReport() async {
        do {
            try await HealthStore.shared.requestAuthorization()
            let snapshot = try await HealthStore.shared.fetchDailySnapshot()
            let scores = ScoreEngine.compute(snapshot: snapshot)

            let service = AIReportService(apiKey: APIKeyStore.shared.key ?? "")
            let report: MorningReport
            if APIKeyStore.shared.key == nil {
                // 未配置密钥 → 直接本地模板（PRD F8 降级）
                report = AIReportService.localTemplate(snapshot: snapshot, scores: scores,
                                                       reason: "未配置大模型 API Key")
            } else {
                report = await service.generate(snapshot: snapshot, scores: scores)
            }

            try? ReportArchive.shared.save(report: report, scores: scores)
            lastReportDate = .now
            SyncService.shared.sendScores(scores, report: report)
            postNotification(report: report)
        } catch {
            // HealthKit 授权 / 数据异常：不发假报告，仅提示
            NotificationCenter.default.post(
                name: .reportFailed, object: nil,
                userInfo: ["error": error.localizedDescription])
        }
    }

    private func postNotification(report: MorningReport) {
        let content = UNMutableNotificationContent()
        content.title = "早安 · 衡分 \(report.balanceScore)"
        content.body = report.summary.isEmpty
            ? "今日晨报已生成，点击查看"
            : String(report.summary.prefix(80))
        content.sound = .default
        let request = UNNotificationRequest(identifier: "morningReport-\(report.date)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

extension Notification.Name {
    static let reportFailed = Notification.Name("heng.reportFailed")
}

// MARK: - API Key 存取（钥匙串；Settings 页写入）
/// 合规要点：密钥仅存本机钥匙串，不落自有服务器（PRD 5.1）
enum APIKeyStore {
    static let shared = APIKeyStore()
    private let service = "com.heng.health"

    var key: String? {
        get { Keychain.read(service: service, account: "llm-api-key") }
        set {
            if let newValue { Keychain.write(newValue, service: service, account: "llm-api-key") }
            else { Keychain.delete(service: service, account: "llm-api-key") }
        }
    }
}

/// 极简钥匙串封装（kSecClass 通用密码）
enum Keychain {
    static func write(_ value: String, service: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 报告存档（本机 JSON 文件，最多保留 90 天）
final class ReportArchive {
    static let shared = ReportArchive()

    private struct ArchivePayload: Codable {
        var report: MorningReport
        var scores: DailyScores
    }

    private var directory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func save(report: MorningReport, scores: DailyScores) throws {
        let name = report.date.formatted(.iso8601.year().month().day())
        let url = directory.appendingPathComponent("report-\(name).json")
        let data = try JSONEncoder().encode(ArchivePayload(report: report, scores: scores))
        try data.write(to: url)
        prune()
    }

    func latest() -> (report: MorningReport, scores: DailyScores)? {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("report-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent } ?? []
        guard let url = files.first,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(ArchivePayload.self, from: data) else {
            return nil
        }
        return (payload.report, payload.scores)
    }

    private func prune(keepDays: Int = 90) {
        let cutoff = Date.now.addingTimeInterval(-Double(keepDays) * 86400)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
            if date < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}

#endif
