import Foundation

// MARK: - 压力指数算法（PRD 4.2 · F1）
/// 平台事实：HealthKit 无连续 RR 间期流，HRV(SDNN) 样本由系统零散写入 ——
/// 压力指数为"准实时"：HRV 样本到达时更新，心率分钟级插值驱动趋势，样本陈旧时权重衰减。
struct StressCalculator {

    struct Input {
        var latestHRV: Double?           // ms（最近一次 SDNN 样本）
        var hrvSampleAge: TimeInterval   // 距今多久
        var hrvBaseline: Double?          // 分时段基线中位数（夜间/日间两套）
        var hrvIQR: Double?              // 基线四分位距
        var currentHeartRate: Double?     // bpm
        var restingBaseline: Double?     // bpm
        var activeEnergyToday: Double?   // kcal
        var activeEnergy7dSameHourAvg: Double?
        var isExercising: Bool           // 锻炼会话中 → 显示"训练中"，不评分
    }

    // 权重（PRD 4.2：62 / 28 / 10）
    static let hrvWeight = 0.62
    static let hrWeight = 0.28
    static let loadWeight = 0.10
    static let emaAlpha = 0.2           // EMA 平滑，防单样本跳变（PRD 4.1）

    private(set) var smoothed: Double = 50   // EMA 状态

    mutating func calculate(_ input: Input) -> StressSample? {
        // ⑤ 运动状态：训练中不评分，避免运动心率污染（PRD 4.2⑤）
        guard !input.isExercising else { return nil }

        // ① HRV 因子：z =（样本 − 分时段基线）/ IQR，取负方向；样本超 6 小时未更新权重衰减至 40%
        var hrvFactor: Double?
        var effectiveHrvWeight = Self.hrvWeight
        if let hrv = input.latestHRV, let base = input.hrvBaseline {
            let denominator = max(input.hrvIQR ?? 1, 1)
            let z = (hrv - base) / denominator
            // z 越低压力越高：z ≥ +1 → 0 分；z ≤ −1.5 → 1.0
            hrvFactor = clamp01((0.4 - z) / 1.9 + 0.2)
            if input.hrvSampleAge > 6 * 3600 {
                effectiveHrvWeight = 0.40
            }
        }
        let hrvWeightUsed = hrvFactor != nil ? effectiveHrvWeight : 0

        // ② 心率因子：z =（当前心率 − 静息基线）/ 8bpm，正方向归一
        var hrFactor: Double?
        if let hr = input.currentHeartRate, let base = input.restingBaseline {
            hrFactor = clamp01((hr - base) / 8 / 1.5)
        }
        let hrWeightUsed = hrFactor != nil ? (Self.hrWeight + (Self.hrvWeight - hrvWeightUsed)) : 0

        // ③ 活动负荷：当日累计 / 近 7 日同时段均值（捕捉"过劳未恢复"）
        var loadFactor: Double?
        if let today = input.activeEnergyToday, let avg7 = input.activeEnergy7dSameHourAvg, avg7 > 0 {
            loadFactor = clamp01(today / avg7 - 0.5)
        }
        let loadWeightUsed = loadFactor != nil ? Self.loadWeight : 0

        // ④ 合成 + 归一化可用权重
        let weightSum = hrvWeightUsed + hrWeightUsed + loadWeightUsed
        guard weightSum > 0 else { return nil }
        var raw = 0.0
        if let f = hrvFactor { raw += f * hrvWeightUsed }
        if let f = hrFactor { raw += f * hrWeightUsed }
        if let f = loadFactor { raw += f * loadWeightUsed }
        raw /= weightSum
        raw = raw * 100

        // EMA 平滑
        smoothed = smoothed + Self.emaAlpha * (raw - smoothed)
        let index = Int(smoothed.rounded())
        return StressSample(index: index, tier: StressTier(index: index), updatedAt: .now)
    }

    /// 压力平衡分 = 100 − 压力指数（用于 F9 衡分参考子分；UI 必须标注"越高越好"）
    static func balanceScore(from index: Int) -> Int { 100 - index }

    /// 数据清洗（PRD 4.1）：心率 >120bpm 时 HRV 参考价值骤降，HRV 因子不参与
    static func hrvSampleIsValid(hrv: Double?, heartRate: Double?) -> Bool {
        guard let hrv, let heartRate else { return hrv != nil }
        return heartRate <= 120 && hrv > 10
    }

    @inline(__always) private func clamp01(_ v: Double) -> Double {
        Swift.min(Swift.max(v, 0), 1)
    }
}
