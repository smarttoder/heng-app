import SwiftUI
import UserNotifications
import HealthKit

// MARK: - 「衡」iPhone App 入口（数据中枢 + AI 晨报，P1–P10）
@main
struct HengPhoneApp: App {
    @State private var theme = ThemeManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        ReportScheduler.shared.register()          // BGTaskScheduler 注册（启动时必须）
        SyncService.shared.activate()
        ThemeManager.shared.onChange = { pack, appearance in
            SyncService.shared.sendTheme(pack: pack, appearance: appearance)
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    var body: some Scene {
        WindowGroup {
            RootPhoneView()
                .environment(theme)
                .preferredColorScheme(theme.scheme)   // 白天 / 黑夜 / 自动
                .onChange(of: scenePhase) { _, phase in
                    // 起床后 / 首次解锁触发晨报（PRD F8）
                    if phase == .active {
                        Task { await ReportScheduler.shared.runIfNeeded() }
                    }
                }
        }
    }
}

struct RootPhoneView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink("P1 · 首页 · 今日总览") { HomeView() }
                NavigationLink("P2 · AI 晨间报告") { MorningReportView() }
                NavigationLink("P3 · 压力详情 · 24h") { StressDetailView() }
                NavigationLink("P4 · 睡眠详情 · 分期") { SleepDetailView() }
                NavigationLink("P5 · 体温趋势") { TempTrendView() }
                NavigationLink("P6 · 心脏 · HRV 预警") { HeartRiskView() }
                NavigationLink("P7 · 代谢 · 体脂") { MetaDetailView() }
                NavigationLink("P8 · 设置 · AI 与隐私") { SettingsView() }
                NavigationLink("P9 · 评分说明 · 三层评分") { ScoreGuideView() }
                NavigationLink("P10 · 主题与个性化") { ThemeStudioView() }
            }
            .navigationTitle("衡")
        }
    }
}

// MARK: - 共享卡片
struct ScoreCard: View {
    let title: String
    let score: Int
    let subtitle: String
    var footnote: String? = nil

    var color: Color {
        switch ScoreGrade(score: score) {
        case .veryHigh, .high: return SemanticPalette.calm
        case .fair: return SemanticPalette.mid
        case .low: return SemanticPalette.warn
        case .veryLow: return SemanticPalette.alert
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(ScoreGrade(score: score).rawValue)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(color.opacity(0.16), in: Capsule())
                    .foregroundStyle(color)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(score)").font(.system(size: 34, weight: .heavy)).foregroundStyle(color)
                Text("分 · 越高越好").font(.caption).foregroundStyle(.secondary)
            }
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            if let footnote {
                Text(footnote).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct WarningBox: View {
    let icon: String
    let title: String
    let message: String
    var isRed: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(icon).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isRed ? SemanticPalette.alert : SemanticPalette.warn).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 14))
    }
}

struct DisclaimerLine: View {
    var body: some View {
        Text(HealthDisclaimer.short)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }
}

// MARK: - P1 首页 · 今日总览
struct HomeView: View {
    @Environment(ThemeManager.self) private var theme
    @State private var latest: (report: MorningReport, scores: DailyScores)?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let latest {
                    // 衡分主卡（睡眠 30 / 恢复 25 / 心血管 25 / 代谢 20）
                    ScoreCard(title: "衡分 · 综合健康", score: latest.scores.balance?.total ?? 0,
                              subtitle: "睡眠 \(latest.scores.sleepBreakdown?.total ?? 0) · 恢复 \(latest.scores.recoveryBreakdown?.total ?? 0) · 心血管 \(latest.scores.cardio?.healthScore ?? 0) · 代谢 \(latest.scores.metabolicPoints ?? 0)",
                              footnote: latest.scores.balance.map { "基于 \($0.dimensionCount)/4 维度计算 · 全部本地计算不上传" })
                    HStack(spacing: 10) {
                        miniChip("睡眠分", latest.scores.sleepBreakdown?.total)
                        miniChip("恢复分", latest.scores.recoveryBreakdown?.total)
                        miniChip("压力平衡", 100 - latest.report.stressDailyAvg)
                    }
                    NavigationLink { MorningReportView() } label: {
                        Label("🤖 今日 AI 晨间报告 · 点击查看", systemImage: "chevron.right")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.current.accent)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(theme.current.accent.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("首次解锁后自动生成今日晨报").font(.caption).foregroundStyle(.secondary)
                        Button("立即生成") {
                            Task { await ReportScheduler.shared.generateTodayReport() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 40)
                }
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("今日")
        .task { latest = ReportArchive.shared.latest() }
    }

    private func miniChip(_ title: String, _ value: Int?) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text("\(value ?? 0)").font(.headline)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - P2 AI 晨间报告
struct MorningReportView: View {
    @State private var latest: (report: MorningReport, scores: DailyScores)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let latest {
                    let report = latest.report
                    HStack(spacing: 8) {
                        Text(report.generatedByAI ? "🤖 由大模型生成" : "🛠 本地引擎生成（降级）")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        Text("覆盖度 \(report.coverage)/22 · 22 项 HealthKit 只读")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    Text(report.summary)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(report.dimensionAnalysis, id: \.dimension) { dim in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(dim.headline).font(.subheadline.weight(.semibold))
                            Text(dim.content).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("今日行动建议").font(.subheadline.weight(.semibold))
                        ForEach(Array(report.suggestions.enumerated()), id: \.offset) { i, s in
                            Text("\(i + 1). \(s)").font(.caption)
                        }
                    }
                    .padding(12)
                    .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    Text(report.generatedByAI
                         ? "本报告由 AI 生成，非医疗诊断建议"
                         : "本报告由本地规则引擎生成，非医疗诊断建议")
                        .font(.caption2).foregroundStyle(.tertiary)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                }
            }
            .padding(16)
        }
        .navigationTitle("AI 晨间报告")
        .task { latest = ReportArchive.shared.latest() }
    }
}

// MARK: - P3 压力详情 · 24h
struct StressDetailView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("压力指数为准实时：由 HRV 样本到达驱动、心率高频插值刷新（PRD 4.1）")
                    .font(.caption).foregroundStyle(.secondary)
                WarningBox(icon: "🌬️", title: "呼吸放松已坚持 4 天",
                           message: "每次 1 分钟训练后，压力平均下降 13 点。建议设为每天 21:30 固定提醒。")
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("压力曲线")
    }
}

// MARK: - P4 睡眠详情 · 分期（+ 评分构成）
struct SleepDetailView: View {
    @State private var night: SleepNightData?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let night {
                    let breakdown = ScoreEngine.sleepScore(night, hrvZ: nil, wristTempDelta: nil)
                    ScoreCard(title: "睡眠分", score: breakdown.total,
                              subtitle: "7:12 · 深睡 \(format(night.deep)) · 效率 \(efficiency(night))%",
                              footnote: "由「衡」依据 HealthKit 数据本地复算，与 watchOS 原生睡眠分可能不同")
                    ForEach(Array(dimRows(breakdown).enumerated()), id: \.offset) { _, row in
                        DimensionBar(label: row.label, points: row.points, max: row.max)
                    }
                    HStack(spacing: 8) {
                        stageLegend("浅睡 \(format(night.core))", .white.opacity(0.4))
                        stageLegend("深睡 \(format(night.deep))", .blue)
                        stageLegend("REM \(format(night.rem))", .purple)
                        stageLegend("清醒 \(format(night.awakeInBed))", .red.opacity(0.6))
                    }
                    .font(.caption2)
                } else {
                    Text("未检测到昨夜睡眠").font(.caption).foregroundStyle(.secondary)
                }
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("睡眠分析")
        .task { night = try? await HealthStore.shared.fetchSleepNight() }
    }

    private func dimRows(_ b: SleepScoreBreakdown) -> [(label: String, points: Double, max: Double)] {
        [("睡眠时长 35%", b.durationPoints, 35), ("就寝规律 20%", b.regularityPoints, 20),
         ("睡眠结构 20%", b.structurePoints, 20), ("连续性 15%", b.continuityPoints, 15),
         ("恢复信号 10%", b.recoveryPoints, 10)]
    }

    private func efficiency(_ n: SleepNightData) -> Int {
        Int(n.totalAsleep / max(n.end.timeIntervalSince(n.start), 1) * 100)
    }
}

struct DimensionBar: View {
    @Environment(ThemeManager.self) private var theme
    let label: String
    let points: Double
    let max: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text("\(Int(points))/\(Int(max))").font(.caption.weight(.semibold))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(theme.current.accent)
                        .frame(width: geo.size.width * points / max)
                }
            }
            .frame(height: 7)
        }
    }
}

// MARK: - P5 体温趋势
struct TempTrendView: View {
    @State private var delta: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text(String(format: "%+.1f", delta ?? 0))
                    .font(.system(size: 44, weight: .heavy))
                Text("较个人夜间基线偏差 · 相对值（非体温计读数）")
                    .font(.caption).foregroundStyle(.secondary)
                WarningBox(icon: "ℹ️", title: "腕温测量条件",
                           message: "需佩戴入睡并开启「睡眠专注模式」，约 5 夜建立个人基线。连续 3 夜偏离基线超过 0.3°C 时推送提醒（女性健康周期温升自动识别并标注，不做异常告警）。不用于发热诊断。")
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("体温趋势")
        .task { delta = try? await HealthStore.shared.wristTempDeltaLastNight() }
    }
}

// MARK: - P6 心脏 · HRV 预警（血压预警替代方案）
struct HeartRiskView: View {
    @State private var cardio = CardiovascularLoad(score: 0, triggeredWarnings: [])
    @State private var acwr: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if !cardio.triggeredWarnings.isEmpty {
                    WarningBox(icon: "⚠️", title: "轻度关注",
                               message: cardio.triggeredWarnings.joined(separator: "；"))
                }
                ScoreCard(title: "心血管健康分（越高越好）", score: cardio.healthScore,
                          subtitle: "= 100 − 心血管负荷分（\(cardio.score)）。由静息心率偏移、HRV 趋势、ACWR、心率恢复加权计算（PRD 4.5）",
                          footnote: "<60 关注，<40 建议休息")
                if let acwr {
                    Text("ACWR 训练负荷比：\(String(format: "%.2f", acwr))（甜区 0.8–1.3）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("预警规则（可在设置调整）").font(.subheadline.weight(.semibold))
                    Text("· 静息心率 > 基线 +7bpm 连续 2 天 → 提醒\n· HRV 连续 3 日下降 → 提醒\n· ACWR > 1.5 → 过载预警\n· 心率恢复持续下降 → 提示\n· watchOS 原生高低心率 / 房颤提醒保持开启")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                Text("非医疗设备 · 无法测量血压，测量请使用专业血压计")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(16)
        }
        .navigationTitle("心脏与预警")
        .task {
            if let snapshot = try? await HealthStore.shared.fetchDailySnapshot() {
                cardio = ScoreEngine.cardiovascularLoad(snapshot)
                acwr = snapshot.activeEnergy7dAvg.flatMap { a7 in
                    snapshot.activeEnergy28dAvg.map { a28 in a28 > 0 ? a7 / a28 : nil }
                } ?? nil
            }
        }
    }
}

// MARK: - P7 代谢 · 体脂
struct MetaDetailView: View {
    @State private var snapshot: DailySnapshot?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let s = snapshot {
                    ScoreCard(title: "代谢分", score: ScoreEngine.metabolicScore(s) ?? 0,
                              subtitle: "BMR 稳定性 40 + 体脂目标达成 40 + 饮水达标 20（PRD 4.6）")
                    HStack(spacing: 10) {
                        statMini("BMR", "\(Int(s.basalEnergy ?? 0)) kcal")
                        statMini("体脂", String(format: "%.1f%%", s.bodyFatPercent ?? 0))
                        statMini("饮水", String(format: "%.1f/%.1f L", s.waterIntake ?? 0, s.waterGoal))
                    }
                    if let problem = ScoreEngine.bmrCrossCheck(snapshot: s, age: 35, isMale: true, heightM: 1.75) {
                        WarningBox(icon: "⚖️", title: "数据源校验提示", message: problem)
                    }
                    WarningBox(icon: "⚖️", title: "体脂秤数据源",
                               message: "体脂、体重、骨骼肌由体脂秤经 Apple 健康自动同步；趋势一律取 7 日滑动平均，屏蔽单日水合波动。")
                } else {
                    ProgressView().padding(.vertical, 30)
                }
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("代谢与体成分")
        .task { snapshot = try? await HealthStore.shared.fetchDailySnapshot() }
    }

    private func statMini(_ k: String, _ v: String) -> some View {
        VStack(spacing: 2) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - P8 设置 · AI 与隐私
struct SettingsView: View {
    @Environment(ThemeManager.self) private var theme
    @AppStorage("heng.sleepGoalHours") private var sleepGoalHours = 8.0
    @AppStorage("heng.maskingEnabled") private var maskingEnabled = true
    @AppStorage("heng.reportTime") private var reportTime = "06:30"
    @State private var apiKeyInput = ""

    var body: some View {
        Form {
            Section("晨间 AI 报告") {
                LabeledContent("最早生成时间") { Text(reportTime) }
                LabeledContent("睡眠目标时长（睡眠分用）") {
                    Picker("", selection: $sleepGoalHours) { Text("7h").tag(7.0); Text("8h").tag(8.0); Text("9h").tag(9.0) }
                        .pickerStyle(.segmented)
                }
            }
            Section("AI 模型") {
                SecureField("API Key（仅存本机钥匙串）", text: $apiKeyInput)
                Button("保存密钥") { APIKeyStore.shared.key = apiKeyInput }
                Toggle("发送前脱敏（默认开启）", isOn: $maskingEnabled)
                LabeledContent("数据留存") { Text("全部数据仅存本机 + iCloud 健康，不上传自有服务器") }
            }
            Section("数据与授权") {
                LabeledContent("Apple 健康权限") { Text("22 项只读 · 已授权") }
                    .foregroundStyle(.secondary)
                Button("导出数据（CSV）") { }
            }
            Section {
                Text(HealthDisclaimer.full)
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .navigationTitle("设置 · AI 与隐私")
    }
}

// MARK: - P9 评分说明 · 三层评分
struct ScoreGuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("三层评分体系（全部本地计算，不上传）")
                    .font(.headline)
                explainer("睡眠分", "昨晚睡得好吗 · 睡眠分析完成后更新 · 5 项构成见 P4")
                explainer("恢复分", "今天身体准备好承受负荷吗 · 每日晨间更新（借鉴 Oura Readiness / WHOOP Recovery）")
                explainer("衡分", "整体健康状态主分 · 睡眠 30% + 恢复 25% + 心血管 25% + 代谢 20%")
                Text("分档（所有 0–100 分通用）：0–40 非常低 / 41–60 低 / 61–80 一般 / 81–95 高 / 96+ 非常高。数据缺失时按可用维度重新归一化，并标注“基于 X/4 维度计算”。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclaimerLine()
            }
            .padding(16)
        }
        .navigationTitle("评分说明")
    }

    private func explainer(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - P10 主题与个性化（Grow 风格主题包 + 自定义 + 外观模式）
struct ThemeStudioView: View {
    @Environment(ThemeManager.self) private var theme
    var packs: [ThemePack] { ThemePacks.presets + [theme.custom] }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // 主题包
                groupCard("主题包 · 点击即应用并同步到手表") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(packs) { pack in
                            ThemeCard(pack: pack, isSelected: theme.current.id == pack.id) {
                                theme.select(pack)
                            }
                        }
                    }
                }
                // 自定义主题
                groupCard("自定义主题 · 选取即应用") {
                    Text("渐变主色").font(.caption).foregroundStyle(.secondary)
                    SwatchRow(selected: theme.custom.accentHex) { theme.editCustom(accent: $0) }
                    Text("渐变辅色").font(.caption).foregroundStyle(.secondary)
                    SwatchRow(selected: theme.custom.secondaryHex) { theme.editCustom(secondary: $0) }
                    Text("心情标语（表盘元气状态条）").font(.caption).foregroundStyle(.secondary)
                    FlowMoods(selected: theme.custom.mood) { theme.editCustom(mood: $0) }
                }
                // 外观模式
                groupCard("外观模式 · 自动切换") {
                    Picker("外观", selection: Binding(
                        get: { theme.appearance },
                        set: { theme.setAppearance($0) })) {
                        ForEach(AppearanceMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("自动规则：06:00–18:00 浅色，其余深色；主题色（品牌渐变）在两种外观下均保持。")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                // 配色语义
                groupCard("配色语义（不随主题变化）") {
                    Text("压力环三档：低 = 主题主色 · 中 = 琥珀（固定）· 高 = 红（固定）。评分分级色（青绿 / 浅青 / 琥珀 / 红）保持一致，避免误读健康状态。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
        .navigationTitle("主题与个性化")
    }

    private func groupCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct ThemeCard: View {
    let pack: ThemePack
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                Circle()
                    .fill(LinearGradient(colors: [pack.accent, pack.secondary],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34, height: 34)
                Text(pack.name).font(.caption.weight(.semibold))
                Text(pack.mood).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? pack.accent : Color.clear, lineWidth: 1.5)
            )
            .overlay(alignment: .topTrailing) {
                if pack.isCustom {
                    Text("自定义")
                        .font(.system(size: 8))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .offset(x: -6, y: 6)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct SwatchRow: View {
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 10), spacing: 8) {
            ForEach(CustomPalette.swatches, id: \.self) { hex in
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 26, height: 26)
                    .overlay(Circle().stroke(
                        selected == hex ? Color.primary : Color.clear, lineWidth: 2))
                    .onTapGesture { onSelect(hex) }
            }
        }
    }
}

struct FlowMoods: View {
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 7) {
            ForEach(CustomPalette.moods, id: \.self) { mood in
                Text(mood)
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(selected == mood ? SemanticPalette.calm.opacity(0.18) : Color.clear,
                                in: Capsule())
                    .overlay(Capsule().stroke(.quaternary, lineWidth: 1))
                    .foregroundStyle(selected == mood ? SemanticPalette.calm : .secondary)
                    .onTapGesture { onSelect(mood) }
            }
        }
    }
}

/// 简易流式布局（iOS 16+ 可直接换用 .layout 的 Layout 协议实现）
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private func format(_ interval: TimeInterval) -> String {
    let h = Int(interval) / 3600, m = Int(interval) % 3600 / 60
    return "\(h):\(String(format: "%02d", m))"
}

private func stageLegend(_ text: String, _ color: Color) -> some View {
    HStack(spacing: 4) {
        Circle().fill(color).frame(width: 7, height: 7)
        Text(text)
    }
}
