import Foundation

// MARK: - 数据模型（对应 PRD F7 / F9 / 第四章）

/// 一次"昨夜 + 昨日"的完整快照，作为评分引擎与 AI 晨报的统一输入。
struct DailySnapshot: Codable {
    var date: Date

    // 睡眠（HealthKit sleepAnalysis，系统分期为准）
    var sleep: SleepNightData?

    // 心血管
    var restingHeartRate: Double?          // bpm
    var restingBaseline: Double?           // 30 日基线中位数
    var hrvLastNight: Double?              // ms（SDNN，夜间均值）
    var hrvNightBaseline: Double?           // 14 日夜间基线中位数
    var hrvIqrForZ: Double?                 // 基线四分位距（z 分分母，PRD 4.2①）
    var hrvTrendDecliningDays: Int?         // 连续下降天数
    var walkingHeartRateRecovery: Double?   // bpm（HRR）
    var hrrBaseline: Double?
    var nightHeartRate: Double?             // 睡眠期心率均值
    var oxygenSaturation: Double?           // %（身体信号因子）

    // 腕温（注意：appleSleepingWristTemperature 返回"相对个人基线的偏差"，非绝对体温）
    var wristTempDelta: Double?            // °C
    var wristTempBaselineReady: Bool

    // 代谢
    var basalEnergy: Double?               // kcal（BMR）
    var activeEnergy: Double?               // kcal
    var activeEnergy7dAvg: Double?          // 近 7 日日均
    var activeEnergy28dAvg: Double?          // 近 28 日日均（ACWR 分母）
    var bodyFatPercent: Double?             // %
    var bodyMass: Double?                    // kg
    var bodyMass7dAvg: Double?               // 7 日滑动均值
    var waterIntake: Double?                 // L
    var waterGoal: Double                     // L（默认 2.0）

    // 压力（由 StressCalculator 从 HRV / 心率因子估算，见 StressCalculator.swift）
    var stress: StressSample?

    // 覆盖度（4.7 数据质量分层）
    var coverage: Int                       // 22 项中可用项数
}

struct SleepNightData: Codable {
    var start: Date
    var end: Date
    var totalAsleep: TimeInterval            // 总睡眠（不含清醒）
    var deep: TimeInterval
    var rem: TimeInterval
    var core: TimeInterval
    var awakeInBed: TimeInterval              // 床上清醒
    var awakenings: Int                       // 夜醒次数
    var latency: TimeInterval                 // 入睡耗时
    var goal: TimeInterval                    // 个人目标（默认 8h）
    var bedtimeDeviation13d: TimeInterval?    // 过去 13 晚就寝时间标准差
    var minHeartRate: Double?
    var avgHeartRate: Double?
}

struct StressSample: Codable {
    var index: Int            // 0–100，越高压力越大（F1）
    var tier: StressTier
    var updatedAt: Date
}

// MARK: - 睡眠分构成（PRD 4.3 / 9.2）
struct SleepScoreBreakdown: Codable, Equatable {
    var durationPoints: Double      // 满分 35
    var regularityPoints: Double    // 满分 20
    var structurePoints: Double      // 满分 20
    var continuityPoints: Double     // 满分 15
    var recoveryPoints: Double       // 满分 10
    var total: Int { Int((durationPoints + regularityPoints + structurePoints
                          + continuityPoints + recoveryPoints).rounded()) }
}

// MARK: - 恢复分构成（PRD 4.4 / 9.3）
struct RecoveryScoreBreakdown: Codable, Equatable {
    var hrvPoints: Double            // 满分 30
    var restingHRPoints: Double      // 满分 20
    var sleepPoints: Double          // 满分 30（= 睡眠分 × 0.3）
    var bodySignalPoints: Double     // 满分 20
    var total: Int { Int((hrvPoints + restingHRPoints + sleepPoints + bodySignalPoints).rounded()) }
}

// MARK: - 衡分（PRD 9.3：睡眠 30 / 恢复 25 / 心血管 25 / 代谢 20；缺失维度归一化）
struct BalanceScore: Codable, Equatable {
    var sleepScore: Int
    var recoveryScore: Int
    var cardiovascularHealth: Int    // = 100 − 心血管负荷分
    var metabolicScore: Int
    var total: Int                   // 已按可用维度归一化的实际衡分
    var dimensionCount: Int          // “基于 X/4 维度计算”标注（9.5）
}

// MARK: - 心血管负荷（PRD 4.5）
struct CardiovascularLoad: Codable, Equatable {
    var score: Int                    // 0–100，越低越好
    var healthScore: Int { 100 - score }   // 越高越好，计入衡分
    var restingHRDeviation: Double? = nil  // bpm（当日 − 30 日基线）
    var hrvDeclineDays: Int? = nil         // 连续下降天数
    var acwr: Double? = nil                // 急性:慢性负荷比（7 日 / 28 日）
    var hrrDeviation: Double? = nil        // HRR 相对 30 日基线
    var triggeredWarnings: [String]
}

// MARK: - 统一输出
struct DailyScores: Codable, Equatable {
    var date: Date
    var sleepBreakdown: SleepScoreBreakdown?
    var recoveryBreakdown: RecoveryScoreBreakdown?
    var balance: BalanceScore?
    var cardio: CardiovascularLoad?
    var metabolicPoints: Int?
    var coverage: Int
    var computedDimensions: Int       // "基于 X/4 维度计算"标注（9.5）
}

// MARK: - 分档（PRD 9.4，所有 0–100 分数通用；压力指数单独见 StressTier）
enum ScoreGrade: String, Codable {
    case veryHigh = "非常高", high = "高", fair = "一般", low = "低", veryLow = "非常低"

    init(score: Int) {
        switch score {
        case 96...: self = .veryHigh
        case 81...95: self = .high
        case 61...80: self = .fair
        case 41...60: self = .low
        default: self = .veryLow
        }
    }

    /// 与语义色一致：青绿 / 浅青 / 琥珀 / 红
    var semanticKey: String {
        switch self {
        case .veryHigh, .high: return "calm"
        case .fair: return "mid"
        case .low: return "warn"
        case .veryLow: return "alert"
        }
    }
}

// MARK: - 压力分档（F1：<34 低 / 34–66 中 / ≥67 高）
enum StressTier: String, Codable {
    case low = "低 · 平衡", mid = "中 · 关注", high = "高 · 需放松"

    init(index: Int) {
        switch index {
        case ..<34: self = .low
        case 34...66: self = .mid
        default: self = .high
        }
    }
}

// MARK: - AI 晨报模型（F8）
struct MorningReport: Codable, Identifiable {
    var id: UUID = UUID()
    var date: Date
    var balanceScore: Int
    var sleepScore: Int
    var recoveryScore: Int
    var stressDailyAvg: Int
    var summary: String
    var dimensionAnalysis: [DimensionAnalysis]
    var suggestions: [String]
    var generatedByAI: Bool          // false = 本地降级模板
    var coverage: Int

    struct DimensionAnalysis: Codable, Equatable {
        var dimension: String        // 睡眠 / 压力 / 心血管 / 代谢
        var headline: String         // 小节标题（如"睡眠 · 睡眠分 82（高）· 7:12"）
        var content: String
    }
}

// MARK: - 非医疗声明（合规，全局固定文案）
enum HealthDisclaimer {
    static let short = "健康参考分，非医学诊断"
    static let full = "「衡」提供的压力评分、心血管负荷预警、代谢估算与 AI 晨报均为健康参考信息，"
                    + "不构成医疗诊断或治疗建议；测量血压、判断发热等需求请使用专业医疗设备并及时就医。"
}
