import Foundation

// MARK: - 晨间 AI 报告服务（PRD F8 / 4.7 / 5.x）
/// 流程：本地评分 → 脱敏摘要 → 数据质量分层 → 调用大模型（OpenAI 兼容协议，如 DeepSeek）
/// → 生成报告；失败 / 覆盖不足时降级本地模板，保证每日不缺席。
final class AIReportService {

    static let shared = AIReportService()

    private let apiKey: String          // 仅存于本机钥匙串的取用方（Settings 注入）
    private let endpoint: URL
    private let model: String
    private let maskingEnabled: Bool

    init(apiKey: String,
         endpoint: URL = URL(string: "https://api.deepseek.com/v1/chat/completions")!,
         model: String = "deepseek-chat",
         maskingEnabled: Bool = true) {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.model = model
        self.maskingEnabled = maskingEnabled
    }

    // MARK: 4.7 数据质量分层
    enum QualityTier {
        case full        // ≥18/22 → 正常调用，标注"高置信"
        case partial     // 12–17 → 调用，缺失项禁止推断
        case insufficient // <12 → 跳过大模型，本地模板

        init(coverage: Int) {
            switch coverage {
            case 18...: self = .full
            case 12...17: self = .partial
            default: self = .insufficient
            }
        }
    }

    // MARK: 生成入口
    func generate(snapshot: DailySnapshot, scores: DailyScores) async -> MorningReport {
        let tier = QualityTier(coverage: snapshot.coverage)

        switch tier {
        case .full, .partial:
            if let report = try? await callLLM(snapshot: snapshot, scores: scores, tier: tier) {
                return report
            }
            return Self.localTemplate(snapshot: snapshot, scores: scores, reason: "AI 服务不可用")
        case .insufficient:
            return Self.localTemplate(snapshot: snapshot, scores: scores,
                                      reason: "数据覆盖不足（\(snapshot.coverage)/22），建议检查佩戴与数据源")
        }
    }

    // MARK: 5.2 脱敏摘要（默认开启；不含姓名 / 位置 / 身份信息）
    /// 仅输出统计摘要：分数、均值、区间、趋势方向。用户可在设置查看每次发送的明文。
    /// anyify：把可选值装箱为 JSON 可序列化的 Any（nil → NSNull）
    private func anyify<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }

    func maskedPayload(snapshot: DailySnapshot, scores: DailyScores) -> [String: Any] {
        var payload: [String: Any] = [
            "date": snapshot.date.formatted(.dateTime.year().month().day()),
            "coverage": snapshot.coverage,
            "scores": [
                "balance": anyify(scores.balance?.total),
                "sleep": anyify(scores.sleepBreakdown?.total),
                "recovery": anyify(scores.recoveryBreakdown?.total),
                "cardiovascularHealth": anyify(scores.cardio?.healthScore),
                "metabolic": anyify(scores.metabolicPoints)
            ],
            "sleep": anyify(snapshot.sleep.map { night -> [String: Any] in
                [
                    "totalMinutes": Int(night.totalAsleep / 60),
                    "deepMinutes": Int(night.deep / 60),
                    "remMinutes": Int(night.rem / 60),
                    "efficiencyPercent": Int(night.totalAsleep / max(night.end.timeIntervalSince(night.start), 1) * 100),
                    "awakenings": night.awakenings
                ]
            }),
            "restingHR": anyify(snapshot.restingHeartRate),
            "hrvLastNight": anyify(snapshot.hrvLastNight),
            "wristTempDelta": anyify(snapshot.wristTempDelta),   // 偏差值，非体温
            "activeEnergy": anyify(snapshot.activeEnergy),
            "bodyFatPercent": anyify(snapshot.bodyFatPercent),
            "waterLiters": anyify(snapshot.waterIntake),
            "waterGoalLiters": snapshot.waterGoal
        ]
        if maskingEnabled {
            // 脱敏模式：不附加任何可回溯字段（此处预留：默认即不采集身份信息）
            payload["privacy"] = "statistical-summary-only"
        }
        return payload
    }
        return payload
    }

    // MARK: 5.3 Prompt（角色与输出结构固定；医疗红线硬约束）
    private func callLLM(snapshot: DailySnapshot, scores: DailyScores,
                        tier: QualityTier) async throws -> MorningReport {
        let system = """
        你是「衡」健康应用的分析助手。用户会提供一份脱敏的每日健康数据摘要。
        规则（必须遵守）：
        1. 不做医疗诊断，不给药物建议；发现指标持续异常时明确建议就医。
        2. 建议必须基于"相对用户自身基线"的变化，而非绝对医学标准；每条建议必须可执行。
        3. 覆盖度标注为"partial"时，缺失项一律写"本期未覆盖"，严禁推断。
        4. 严格按 JSON 输出，结构：
        {"summary":"一段话总评","dimensions":[{"dimension":"睡眠","headline":"...","content":"..."}],
         "suggestions":["...","...","..."]}
        5. 输出末尾附免责声明："本报告由 AI 生成，非医疗诊断建议。"
        """

        var userContent = String(data: try JSONSerialization.data(
            withJSONObject: maskedPayload(snapshot: snapshot, scores: scores),
            options: [.sortedKeys]), encoding: .utf8) ?? "{}"
        userContent = "coverage-tier: \(tier == .full ? "full" : "partial")\n" + userContent

        let body: [String: Any] = [
            "model": model,
            "temperature": 0.3,          // 结构稳定（PRD 5.3）
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userContent]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }

        // 解析 choices[0].message.content → JSON
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = root?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content = message?["content"] as? String ?? ""
        guard let jsonData = extractJSON(from: content),
              let parsed = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        let summary = parsed["summary"] as? String ?? ""
        let suggestions = parsed["suggestions"] as? [String] ?? []
        let dims = (parsed["dimensions"] as? [[String: Any]])?.compactMap { d -> MorningReport.DimensionAnalysis? in
            guard let dim = d["dimension"] as? String,
                  let headline = d["headline"] as? String,
                  let text = d["content"] as? String else { return nil }
            return MorningReport.DimensionAnalysis(dimension: dim, headline: headline, content: text)
        } ?? []

        return MorningReport(
            date: snapshot.date,
            balanceScore: scores.balance?.total ?? 0,
            sleepScore: scores.sleepBreakdown?.total ?? 0,
            recoveryScore: scores.recoveryBreakdown?.total ?? 0,
            stressDailyAvg: snapshot.stress.map { 100 - $0.index } ?? 59,   // 压力平衡分（100 − 指数）
            summary: summary,
            dimensionAnalysis: dims,
            suggestions: suggestions.isEmpty
                ? ["今日数据已记录，保持规律作息", "饮水补足至目标", "22:30 前开启睡眠专注"]
                : suggestions,
            generatedByAI: true,
            coverage: snapshot.coverage
        )
    }

    /// 模型偶尔输出 ```json 包裹的文本，做一次宽容提取
    private func extractJSON(from text: String) -> Data? {
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            return String(text[start...end]).data(using: .utf8)
        }
        return nil
    }

    // MARK: 本地降级模板（PRD F8：保证每日不缺席）
    static func localTemplate(snapshot: DailySnapshot, scores: DailyScores,
                              reason: String) -> MorningReport {
        let sleep = scores.sleepBreakdown.map { "睡眠分 \($0.total)（\(ScoreGrade(score: $0.total).rawValue)）" } ?? "睡眠数据缺失"
        let recovery = scores.recoveryBreakdown.map { "恢复分 \($0.total)" } ?? "恢复分数据不足"
        let cardio = scores.cardio.map { "心血管健康分 \($0.healthScore)" } ?? "心血管数据不足"

        return MorningReport(
            date: snapshot.date,
            balanceScore: scores.balance?.total ?? 0,
            sleepScore: scores.sleepBreakdown?.total ?? 0,
            recoveryScore: scores.recoveryBreakdown?.total ?? 0,
            stressDailyAvg: 59,
            summary: "今日晨报由本地引擎生成（\(reason)）。\(sleep)，\(recovery)，\(cardio)。",
            dimensionAnalysis: [
                .init(dimension: "睡眠", headline: sleep,
                      content: snapshot.sleep.map { "总时长 \($0.totalAsleep / 3600) 小时，夜醒 \($0.awakenings) 次。" } ?? "昨晚未检测到睡眠记录。"),
                .init(dimension: "心血管", headline: cardio,
                      content: scores.cardio?.triggeredWarnings.joined(separator: "；") ?? "暂无预警。"),
                .init(dimension: "代谢", headline: "代谢数据",
                      content: snapshot.basalEnergy.map { "静息能量 \($0) kcal。" } ?? "代谢数据缺失。")
            ],
            suggestions: ["饮水补足至目标", "22:30 前开启睡眠专注", "数据源异常时请在设置中检查健康权限"],
            generatedByAI: false,
            coverage: snapshot.coverage
        )
    }
}
