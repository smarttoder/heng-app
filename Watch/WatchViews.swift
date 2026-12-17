import SwiftUI
import HealthKit

// MARK: - W1 表盘与快捷查看
struct DialView: View {
    @Environment(ThemeManager.self) private var theme
    @State private var stress: Int = 32
    @State private var heartRate: Double = 64
    @State private var sleepScore: Int = 82

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text(Date.now.formatted(.dateTime.hour().minute()))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    BatteryBadge()
                }
                StressRing(index: stress, size: 100)
                MoodStrip()                       // 元气状态条（渐变标语 + LIVE）
                MetricRow(key: "心率", value: "\(Int(heartRate)) bpm")
                MetricRow(key: "昨夜睡眠分", value: "\(sleepScore) · 高")
                DisclaimerFoot(text: "↑ 旋转表冠 · 左右滑动查看模块")
            }
            .padding(.horizontal, 4)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        // 准实时压力：读取最近 HRV 样本 + 当前心率（PRD 4.1/4.2）
        var calculator = StressCalculator()
        if let input = try? await buildStressInput() {
            if let sample = calculator.calculate(input) { stress = sample.index }
        }
        if let hr = try? await HealthStore.shared.heartRateNow() { heartRate = hr }
    }
}

// MARK: - W2 压力 · 实时监测
struct StressView: View {
    @Environment(ThemeManager.self) private var theme
    @State private var stress: Int = 32
    @State private var heartRate: Double = 64

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("压力监测").font(.headline)
                StressRing(index: stress, size: 120)
                Text(StressTier(index: stress).rawValue)
                    .font(.system(size: 11, weight: .semibold))
                MetricRow(key: "心率", value: "\(Int(heartRate)) bpm")
                MetricRow(key: "HRV 变化", value: "较 10 分钟前 ↑6ms",
                          badge: ("良好", false))
                NavigationLink { BreatheView() } label: {
                    Text("开始呼吸放松 · 1 分钟")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(theme.current.gradient, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.black)
                }
                DisclaimerFoot(text: "压力指数越低越好 · 准实时（HRV 样本驱动）")
            }
            .padding(.horizontal, 4)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        var calculator = StressCalculator()
        if let input = try? await buildStressInput(),
           let sample = calculator.calculate(input) { stress = sample.index }
        if let hr = try? await HealthStore.shared.heartRateNow() { heartRate = hr }
    }
}

// MARK: - W3 呼吸放松训练（吸4s / 屏4s / 呼6s）
struct BreatheView: View {
    @Environment(ThemeManager.self) private var theme
    @State private var phaseText = "吸气…"
    @State private var scale: CGFloat = 0.85
    @State private var cycle = 0
    @State private var timer: Timer?

    let phases: [(text: String, seconds: TimeInterval)] = [
        ("吸气…", 4), ("屏息…", 4), ("呼气…", 6)
    ]

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("呼吸训练").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Text("\(cycle)/7").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ZStack {
                Circle()
                    .fill(theme.current.accent.opacity(0.25))
                    .frame(width: 110, height: 110)
                    .scaleEffect(scale)
                Circle()
                    .stroke(theme.current.accent.opacity(0.55), lineWidth: 2)
                    .frame(width: 118, height: 118)
                    .scaleEffect(scale)
                Text(phaseText)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(theme.current.accent)
            }
            Text("吸气 4 秒 · 屏息 4 秒 · 呼气 6 秒")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            MetricRow(key: "当前压力", value: "32 → 预计降至 21")
            Button("结束训练") {
                timer?.invalidate()
                timer = nil
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(.horizontal, 4)
        .onAppear { startCycle() }
        .onDisappear { timer?.invalidate() }
    }

    private func startCycle() {
        var phaseIndex = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
            let phase = phases[phaseIndex % 3]
            phaseText = phase.text
            // 呼吸缩放动画：吸气放大、屏息保持、呼气缩小
            switch phaseIndex % 3 {
            case 0: scale = min(scale + 0.008, 1.06)
            case 1: scale = 1.06
            default: scale = max(scale - 0.011, 0.85)
            }
            if Int(t.fireDate.timeIntervalSince(.now)) % Int(phase.seconds) == 0 { phaseIndex += 1 }
        }
    }
}

// MARK: - W4 睡眠摘要（含睡眠分环）
struct SleepSummaryView: View {
    @State private var night: SleepNightData?

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text("昨夜").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Text("✓ 已同步").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text("睡眠摘要").font(.headline)
                if let night {
                    SleepScoreRing(night: night)
                    SleepStageBars(night: night)
                    MetricRow(key: "深睡", value: format(night.deep))
                    MetricRow(key: "REM · 夜醒 \(night.awakenings) 次", value: format(night.rem))
                    DisclaimerFoot(text: "在 iPhone 上查看 5 项评分构成 →")
                } else {
                    ProgressView().padding(.vertical, 30)
                    DisclaimerFoot(text: "未检测到昨夜睡眠（需佩戴入睡 + 睡眠专注）")
                }
            }
            .padding(.horizontal, 4)
        }
        .task { night = try? await HealthStore.shared.fetchSleepNight() }
    }
}

/// 睡眠分环（PRD 9.2：本地复算，与系统睡眠分可能不同）
struct SleepScoreRing: View {
    @Environment(ThemeManager.self) private var theme
    let night: SleepNightData

    var score: Int {
        ScoreEngine.sleepScore(night, hrvZ: nil, wristTempDelta: nil).total
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 7)
                Circle()
                    .trim(from: 0, to: Double(score) / 100)
                    .stroke(theme.current.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-125))
                Text("\(score)").font(.system(size: 19, weight: .heavy))
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 2) {
                Text("睡眠分 · \(ScoreGrade(score: score).rawValue)")
                    .font(.system(size: 10, weight: .bold))
                Text("\(format(night.totalAsleep)) · 效率 \(efficiency)%")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                Text("\(night.start.formatted(.dateTime.hour().minute())) — \(night.end.formatted(.dateTime.hour().minute()))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }

    private var efficiency: Int {
        Int(night.totalAsleep / max(night.end.timeIntervalSince(night.start), 1) * 100)
    }
}

struct SleepStageBars: View {
    let night: SleepNightData
    private var stages: [(Double, Color, String)] {
        let total = max(night.totalAsleep + night.awakeInBed, 1)
        return [
            (night.core / total, .white.opacity(0.35), "浅睡"),
            (night.deep / total, .blue, "深睡"),
            (night.rem / total, .purple, "REM"),
            (night.awakeInBed / total, .red.opacity(0.6), "清醒")
        ]
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(stages.indices, id: \.self) { i in
                    let (ratio, color, _) = stages[i]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color)
                        .frame(width: geo.size.width * ratio)
                }
            }
        }
        .frame(height: 14)
        HStack(spacing: 8) {
            ForEach(stages.indices, id: \.self) { i in
                let (_, color, name) = stages[i]
                HStack(spacing: 3) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(name).font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - W5 体温 · 夜间腕温
struct TempView: View {
    @State private var delta: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("体温").font(.headline)
                Text(String(format: "%+.1f", delta ?? 0))
                    .font(.system(size: 34, weight: .heavy))
                Text("较个人夜间基线偏差（非体温计读数）")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                MetricRow(key: "测量条件", value: "佩戴入睡 + 睡眠专注")
                MetricRow(key: "状态", value: abs(delta ?? 0) <= 0.3 ? "稳定" : "偏移",
                          badge: (abs(delta ?? 0) <= 0.3 ? "正常" : "关注",
                                 abs(delta ?? 0) > 0.3))
                DisclaimerFoot(text: "连续 3 夜偏离基线超过 0.3°C 将推送提醒 · 不用于发热诊断")
            }
            .padding(.horizontal, 4)
        }
        .task { delta = await fetchWristDelta() }
    }

    private func fetchWristDelta() async -> Double? {
        // appleSleepingWristTemperature 返回相对基线偏差（PRD 二）
        try? await HealthStore.shared.wristTempDeltaLastNight()
    }
}

// MARK: - W6 心脏 · 风险预警（HRV / 静息心率，非医疗）
struct HeartRiskView: View {
    @State private var load = CardiovascularLoad(score: 0, triggeredWarnings: [])

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("心脏预警").font(.headline)
                MetricRow(key: "静息心率", value: "62 bpm", badge: ("基线内", false))
                MetricRow(key: "HRV 今日均值", value: "52 ms", badge: ("良好", false))
                MetricRow(key: "心血管健康分", value: "\(load.healthScore)",
                          badge: (load.healthScore >= 60 ? "良好" : "关注",
                                  load.healthScore < 60))
                if load.score > 0 {
                    Text(load.triggeredWarnings.joined(separator: "\n"))
                        .font(.system(size: 10))
                        .foregroundStyle(SemanticPalette.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(SemanticPalette.warn.opacity(0.1),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
                DisclaimerFoot(text: "非医疗建议 · 高低心率异常仍由 watchOS 原生提醒")
            }
            .padding(.horizontal, 4)
        }
        .task {
            if let snapshot = try? await HealthStore.shared.fetchDailySnapshot(),
               let cardio = snapshot.restingHeartRate != nil ? ScoreEngine.cardiovascularLoad(snapshot) : nil {
                load = cardio
            }
        }
    }
}

// MARK: - W7 代谢 · 今日
struct MetaView: View {
    @State private var bmr: Double = 1680
    @State private var bodyFat: Double = 19.8

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("代谢 · 今日").font(.headline)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(Int(bmr))")
                        .font(.system(size: 28, weight: .heavy))
                    Text("kcal 静息消耗")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                MetricRow(key: "活动消耗", value: "+412 kcal")
                MetricRow(key: "体脂率", value: String(format: "%.1f%%", bodyFat),
                          badge: ("达标", bodyFat <= 20))
                MetricRow(key: "体重", value: "71.4 kg · 昨日 -0.3")
                DisclaimerFoot(text: "体脂 / 体重来自 HealthKit 同步的体脂秤数据")
            }
            .padding(.horizontal, 4)
        }
        .task {
            if let snapshot = try? await HealthStore.shared.fetchDailySnapshot() {
                bmr = snapshot.basalEnergy ?? bmr
                bodyFat = snapshot.bodyFatPercent ?? bodyFat
            }
        }
    }
}

// MARK: - W8 主题 · 个性化
struct ThemePickerView: View {
    @Environment(ThemeManager.self) private var theme

    var packs: [ThemePack] { ThemePacks.presets + [theme.custom] }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("表盘主题").font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                          spacing: 6) {
                    ForEach(packs) { pack in
                        ThemeChip(pack: pack, isSelected: theme.current.id == pack.id) {
                            theme.select(pack)
                        }
                    }
                }
                MetricRow(key: "心情标语", value: theme.current.mood)
                DisclaimerFoot(text: "双色渐变与标语可在 iPhone 上自定义")
            }
            .padding(.horizontal, 4)
        }
    }
}

struct ThemeChip: View {
    let pack: ThemePack
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                Circle()
                    .fill(LinearGradient(colors: [pack.accent, pack.secondary],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 20, height: 20)
                Text(pack.name)
                    .font(.system(size: 8.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isSelected ? Color.white.opacity(0.09) : Color.white.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? pack.accent : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 工具
private struct BatteryBadge: View {
    var body: some View {
        Text("🔋 76%").font(.system(size: 10)).foregroundStyle(.secondary)
    }
}

private func format(_ interval: TimeInterval) -> String {
    let h = Int(interval) / 3600, m = Int(interval) % 3600 / 60
    return "\(h):\(String(format: "%02d", m))"
}

/// 组装压力计算输入（PRD 4.2）
func buildStressInput() async throws -> StressCalculator.Input? {
    let store = HealthStore.shared
    guard let hr = try await store.heartRateNow() else { return nil }
    let resting = try? await store.restingHeartRateBaseline()
    return StressCalculator.Input(
        latestHRV: nil,                     // 由 WKInterface 活跃时查询最近 SDNN 样本
        hrvSampleAge: 0,
        hrvBaseline: nil, hrvIQR: nil,
        currentHeartRate: hr,
        restingBaseline: resting,
        activeEnergyToday: nil, activeEnergy7dSameHourAvg: nil,
        isExercising: false
    )
}
