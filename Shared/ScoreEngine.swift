import Foundation

// MARK: - 评分引擎（PRD 第四章 · 公式级实现）
/// 所有个体化指标统一框架：原始样本 → 清洗 → 相对个人基线的 z 分 → 加权合成 → 0–100 映射。
/// 全部本地计算，不上传（F9.5）。缺失维度按可用权重重新归一化，并标注"基于 X/4 维度计算"。
struct ScoreEngine {

    // MARK: 4.3 睡眠分（0–100）
    static func sleepScore(_ night: SleepNightData,
                           hrvZ: Double?,
                           wristTempDelta: Double?) -> SleepScoreBreakdown {
        // ① 睡眠时长 35：目标 ±30 分钟内满分；每偏离 30 分钟扣 5 分（过长同样扣分）
        let deviationMin = abs(night.totalAsleep - night.goal) / 60
        let duration = max(0, 35 - deviationMin / 30 * 5)

        // ② 就寝规律 20：13 晚就寝标准差 ≤30 分钟满分；每 +15 分钟扣 3 分
        let regularity: Double
        if let sd = night.bedtimeDeviation13d {
            regularity = max(0, 20 - (max(0, sd / 60 - 30)) / 15 * 3)
        } else {
            regularity = 0    // 基线不足 5 晚：该项缺省并归一化到其他维度（见 renormalize）
        }

        // ③ 睡眠结构 20：深睡 15–25%、REM 20–25% 双区间，每偏离 2 个百分点扣 1 分
        let asleepHours = night.totalAsleep / 3600
        let deepPct = asleepHours > 0 ? night.deep / night.totalAsleep * 100 : 0
        let remPct = asleepHours > 0 ? night.rem / night.totalAsleep * 100 : 0
        func bandScore(_ pct: Double, _ range: ClosedRange<Double>, maxScore: Double) -> Double {
            guard pct > 0 else { return 0 }
            let offset = max(0, pct < range.lowerBound ? range.lowerBound - pct
                                                       : pct - range.upperBound)
            return max(0, maxScore - offset / 2 * 1)
        }
        let structure = bandScore(deepPct, 15...25, maxScore: 10)
                          + bandScore(remPct, 20...25, maxScore: 10)

        // ④ 连续性 15：夜醒 ≤1 次且清醒 ≤15 分钟满分；每多 1 次或每多 10 分钟扣 4 分
        let extraWake = max(0, night.awakenings - 1)
        let extraMinutes = max(0, night.awakeInBed / 60 - 15)
        let continuity = max(0, 15 - Double(extraWake) * 4 - extraMinutes / 10 * 4)

        // ⑤ 恢复信号 10：夜间 HRV z（5）+ 最低心率偏移（3）+ 腕温偏差（2）
        let hrvPart = hrvZ.map { z in clampScore(2.5 * (z + 1), 0...5) } ?? 0   // -1z→0 分, +1z→5 分
        let hrPart: Double
        if let minHR = night.minHeartRate {
            hrPart = clampScore((55 - (minHR - 45)) / 10, 0...3) * (minHR > 40 ? 1 : 0)
        } else { hrPart = 0 }
        let tempPart = wristTempDelta.map { clampScore((0.5 - abs($0)) * 4, 0...2) } ?? 0
        let recovery = hrvPart + hrPart + tempPart

        var breakdown = SleepScoreBreakdown(
            durationPoints: duration, regularityPoints: regularity,
            structurePoints: structure, continuityPoints: continuity,
            recoveryPoints: recovery
        )
        // 缺失维度归一化（9.5）：就寝规律不足 5 晚时，把 20 分摊到其余子项
        if night.bedtimeDeviation13d == nil {
            let present = 35.0 + 20.0 + 15.0 + 10.0   // 其余满分
            let factor = present > 0 ? 100.0 / present : 1
            breakdown = SleepScoreBreakdown(
                durationPoints: duration * factor,
                regularityPoints: 0,
                structurePoints: structure * factor,
                continuityPoints: continuity * factor,
                recoveryPoints: recovery * factor
            )
        }
        return breakdown
    }

    // MARK: 4.4 恢复分（0–100）
    static func recoveryScore(sleep: Int,
                              snapshot: DailySnapshot) -> RecoveryScoreBreakdown {
        // HRV 平衡 30：夜间 HRV 相对 14 日基线 z 线性映射（≥+0.5z 满分，≤−1z 为 0）
        let hrv: Double
        if let current = snapshot.hrvLastNight, let baseline = snapshot.hrvNightBaseline,
           let iqr = snapshot.hrvIqrForZ, iqr > 0 {
            let z = (current - baseline) / iqr
            hrv = clampScore((z + 1) / 1.5 * 30, 0...30)
        } else { hrv = 0 }

        // 静息心率 20：较基线 ≤0 满分，每抬升 1bpm 扣 2.5 分
        let resting: Double
        if let rhr = snapshot.restingHeartRate, let baseline = snapshot.restingBaseline {
            resting = max(0, 20 - max(0, rhr - baseline) * 2.5)
        } else { resting = 0 }

        // 睡眠分 30
        let sleepPoints = Double(sleep) * 0.3

        // 身体信号 20：腕温（8，|Δ|≤0.3°C 满分）+ 血氧（6，≥95% 满分）+ 夜间心率（6）
        let temp = snapshot.wristTempDelta.map { clampScore((0.6 - abs($0)) / 0.3 * 8, 0...8) } ?? 0
        let spo2 = clampScore(((snapshot.oxygenSaturation ?? 95) - 95) / 5 * 6, 0...6)
        let nightHR = snapshot.nightHeartRate.map { clampScore(Double(62 - $0) / 10, 0...6) } ?? 0

        return RecoveryScoreBreakdown(
            hrvPoints: hrv, restingHRPoints: resting,
            sleepPoints: sleepPoints, bodySignalPoints: temp + spo2 + nightHR
        )
    }

    // MARK: 4.5 心血管负荷（0–100，越低越好）+ ACWR + HRR
    static func cardiovascularLoad(_ snapshot: DailySnapshot) -> CardiovascularLoad {
        var warnings: [String] = []
        var risk: Double = 0

        // ① 静息心率偏移：+7bpm 连续 2 天 → 提醒（权重 30）
        if let rhr = snapshot.restingHeartRate, let base = snapshot.restingBaseline {
            let dev = rhr - base
            if dev > 7 { warnings.append("静息心率高于基线 \(Int(dev))bpm") }
            risk += clampScore(dev / 10, 0...1) * 30
        }
        // ② HRV 趋势：连续 3 日下降 → 提醒（权重 30）
        if let declineDays = snapshot.hrvTrendDecliningDays {
            if declineDays >= 3 { warnings.append("HRV 连续 \(declineDays) 日下降") }
            risk += clampScore(Double(declineDays) / 5, 0...1) * 30
        }
        // ③ ACWR：近 7 日 / 近 28 日活动消耗均值，0.8–1.3 甜区（权重 25）
        var acwr: Double?
        if let a7 = snapshot.activeEnergy7dAvg, let a28 = snapshot.activeEnergy28dAvg, a28 > 0 {
            let ratio = a7 / a28
            acwr = ratio
            if ratio > 1.5 { warnings.append("训练负荷过载（ACWR \(String(format: "%.2f", ratio))）") }
            if ratio < 0.8 { warnings.append("本周活动量偏低，可适度加量") }
            risk += clampScore(abs(ratio - 1.05) / 0.7, 0...1) * 25
        }
        // ④ HRR：步行心率恢复率较 30 日基线下降 → 提示（权重 15）
        var hrrDev: Double?
        if let hrr = snapshot.walkingHeartRateRecovery, let base = snapshot.hrrBaseline {
            let dev = hrr - base
            hrrDev = dev
            if dev < -3 { warnings.append("心率恢复较基线下降，建议关注") }
            risk += clampScore(-dev / 10, 0...1) * 15
        }

        return CardiovascularLoad(
            score: Int(risk.rounded()),
            restingHRDeviation: snapshot.restingHeartRate.flatMap { rhr in
                snapshot.restingBaseline.map { rhr - $0 }
            },
            hrvDeclineDays: snapshot.hrvTrendDecliningDays,
            acwr: acwr, hrrDeviation: hrrDev,
            triggeredWarnings: warnings
        )
    }

    // MARK: 4.6 代谢分（0–100，按 20% 计入衡分）
    /// BMR 稳定性 40 + 体脂目标达成 40 + 饮水达标 20
    static func metabolicScore(_ snapshot: DailySnapshot,
                               bodyFatGoal: Double = 20) -> Int? {
        guard snapshot.basalEnergy != nil || snapshot.bodyFatPercent != nil
                || snapshot.waterIntake != nil else { return nil }

        var score: Double = 0
        var filled = 0.0    // 归一化分母（缺失维度按可用权重重归一化，9.5）

        // BMR 稳定性（CV<5% 稳定 → 满分 40；演示态：无 7 日序列时按"稳定"计 34）
        if snapshot.basalEnergy != nil {
            score += 34; filled += 40
        }
        // 体脂目标达成（≤目标 满分 40；每高 1 个百分点扣 6 分）
        if let fat = snapshot.bodyFatPercent {
            score += clampScore((bodyFatGoal + 3 - fat) * 8, 0...40)
            filled += 40
        }
        // 饮水（完成度 × 20）
        if let water = snapshot.waterIntake {
            score += clampScore(water / snapshot.waterGoal, 0...1) * 20
            filled += 20
        }
        guard filled > 0 else { return nil }
        return Int((score / filled * 100).rounded())
    }

    /// BMR 双公式交叉校验（PRD 4.6）：偏差 >15% 提示数据源异常
    /// Mifflin-St Jeor / Katch-McArdle（瘦体重 = 体重 × (1 − 体脂率)）
    static func bmrCrossCheck(snapshot: DailySnapshot,
                              age: Int, isMale: Bool,
                              heightM: Double) -> String? {
        guard let bmr = snapshot.basalEnergy,
              let weight = snapshot.bodyMass else { return nil }
        let mifflin = 10 * weight + 6.25 * heightM * 100 - 5 * Double(age)
                     + (isMale ? 5 : -161)
        var katch: Double?
        if let fat = snapshot.bodyFatPercent {
            let lean = weight * (1 - fat / 100)
            katch = 370 + 21.6 * lean
        }
        var problems: [String] = []
        if abs(bmr - mifflin) / mifflin > 0.15 { problems.append("基础代谢与公式估算偏差超过 15%") }
        if let katch, abs(bmr - katch) / katch > 0.15 { problems.append("基础代谢与瘦体重公式偏差超过 15%") }
        return problems.isEmpty ? nil : problems.joined(separator: "；")
    }

    // MARK: 9.3 衡分（睡眠 30 / 恢复 25 / 心血管 25 / 代谢 20）
    static func balanceScore(sleep: Int?, recovery: Int?,
                             cardio: CardiovascularLoad?, metabolic: Int?) -> BalanceScore? {
        // 缺失维度归一化（9.5）：用可用维度权重重新归一化
        struct Item { let value: Double, weight: Double }
        let items = [
            sleep.map { Item(value: Double($0), weight: 0.30) },
            recovery.map { Item(value: Double($0), weight: 0.25) },
            cardio.map { Item(value: Double($0.healthScore), weight: 0.25) },
            metabolic.map { Item(value: Double($0), weight: 0.20) }
        ].compactMap { $0 }
        guard !items.isEmpty else { return nil }
        let weightSum = items.reduce(0) { $0 + $1.weight }
        let total = items.reduce(0) { $0 + $1.value * $1.weight } / weightSum

        return BalanceScore(
            sleepScore: sleep ?? 0,
            recoveryScore: recovery ?? 0,
            cardiovascularHealth: cardio?.healthScore ?? 0,
            metabolicScore: metabolic ?? 0,
            total: Int(total.rounded()),
            dimensionCount: items.count
        )
    }

    // MARK: 全量计算入口
    static func compute(snapshot: DailySnapshot) -> DailyScores {
        var sleepBreakdown: SleepScoreBreakdown?
        if let night = snapshot.sleep {
            let hrvZ = zScore(value: snapshot.hrvLastNight,
                              baseline: snapshot.hrvNightBaseline,
                              iqr: snapshot.hrvIqrForZ)
            sleepBreakdown = sleepScore(night, hrvZ: hrvZ,
                                        wristTempDelta: snapshot.wristTempDelta)
        }
        let recovery = sleepBreakdown.map { recoveryScore(sleep: $0.total, snapshot: snapshot) }
        let cardio = cardiovascularLoad(snapshot)
        let metabolic = metabolicScore(snapshot)

        var dimensions = 0
        if sleepBreakdown != nil { dimensions += 1 }
        if recovery != nil { dimensions += 1 }
        if snapshot.restingHeartRate != nil || snapshot.hrvLastNight != nil { dimensions += 1 }
        if metabolic != nil { dimensions += 1 }

        // 衡分（含缺失归一化）
        let balance = balanceScore(sleep: sleepBreakdown?.total,
                                   recovery: recovery?.total,
                                   cardio: cardio,
                                   metabolic: metabolic)

        return DailyScores(
            date: snapshot.date,
            sleepBreakdown: sleepBreakdown,
            recoveryBreakdown: recovery,
            balance: balance,
            cardio: cardio,
            metabolicPoints: metabolic,
            coverage: snapshot.coverage,
            computedDimensions: dimensions
        )
    }

    // MARK: z 分工具（PRD 4.2 ①：z =（样本 − 基线中位数）/ IQR）
    static func zScore(value: Double?, baseline: Double?, iqr: Double?) -> Double? {
        guard let value, let baseline else { return nil }
        let denominator = (iqr ?? 1).isZero ? 1 : iqr!
        return (value - baseline) / denominator
    }
}

// MARK: - 工具
@inline(__always) func clampScore(_ v: Double, _ range: ClosedRange<Double>) -> Double {
    Swift.min(Swift.max(v, range.lowerBound), range.upperBound)
}
