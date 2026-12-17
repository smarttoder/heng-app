import Foundation
import WatchConnectivity

// MARK: - 双端同步（WatchConnectivity）：主题包 + 外观模式 + 最新评分（PRD F10）
/// 双端共用一个文件：iPhone 为主端（代选并下发），Watch 变更后回传。
final class SyncService: NSObject, WCSessionDelegate {

    static let shared = SyncService()

    private override init() { super.init() }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        }
    }

    // MARK: 发送（主题 / 外观变更时由 ThemeManager.onChange 调用）
    func sendTheme(pack: ThemePack, appearance: AppearanceMode) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let context: [String: Any] = [
            "theme": (try? JSONEncoder().encode(pack))?.base64EncodedString() ?? "",
            "appearance": appearance.rawValue,
            "sentAt": Date.now.timeIntervalSince1970
        ]
        // applicationContext：低频、必须最新 —— 适合配置同步（系统自动去重 / 排队）
        try? WCSession.default.updateApplicationContext(context)
    }

    private struct SyncPayload: Codable {
        var scores: DailyScores
        var report: MorningReport?
    }

    func sendScores(_ scores: DailyScores, report: MorningReport?) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let payload = try? JSONEncoder().encode(SyncPayload(scores: scores, report: report))
                .base64EncodedString() else { return }
        try? WCSession.default.updateApplicationContext(["daily": payload])
    }

    // MARK: WCSessionDelegate
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        // 激活完成：无额外处理；错误由系统日志观测
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        // 收到对端配置 → 静默落盘（不再回发，避免回声）
        if let themeB64 = applicationContext["theme"] as? String,
           let data = Data(base64Encoded: themeB64),
           let pack = try? JSONDecoder().decode(ThemePack.self, from: data) {
            let appearance = (applicationContext["appearance"] as? String)
                .flatMap(AppearanceMode.init(rawValue:))
            Task { @MainActor in
                ThemeManager.shared.applyRemote(pack: pack, appearance: appearance)
            }
        }
        if let appearanceRaw = applicationContext["appearance"] as? String,
           let appearance = AppearanceMode(rawValue: appearanceRaw) {
            Task { @MainActor in
                ThemeManager.shared.applyRemote(pack: nil, appearance: appearance)
            }
        }
    }
}
