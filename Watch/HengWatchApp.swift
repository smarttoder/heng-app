import SwiftUI

// MARK: - 「衡」Watch App 入口（Watch 8 屏：W1–W8）
@main
struct HengWatchApp: App {
    @State private var theme = ThemeManager.shared

    init() {
        SyncService.shared.activate()
        // 主题/外观变更 → 双端同步（WatchConnectivity applicationContext）
        ThemeManager.shared.onChange = { pack, appearance in
            SyncService.shared.sendTheme(pack: pack, appearance: appearance)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootWatchView()
                .environment(theme)
                .preferredColorScheme(theme.scheme)   // 外观模式：自动/白天/黑夜
        }
    }
}

struct RootWatchView: View {
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        TabView {
            DialView()            // W1 表盘与快捷查看（压力环 + 元气状态条）
            StressView()          // W2 压力 · 实时监测
            BreatheView()         // W3 呼吸放松训练
            SleepSummaryView()    // W4 睡眠摘要（含睡眠分环）
            TempView()            // W5 体温 · 夜间腕温（相对基线偏差）
            HeartRiskView()       // W6 心脏 · 风险预警（非医疗）
            MetaView()            // W7 代谢 · 今日
            ThemePickerView()      // W8 主题 · 个性化
        }
        .tabViewStyle(.page)
    }
}

// MARK: - 共享小组件

/// 表盘压力环（主题主色为低档色；中=琥珀 / 高=红 固定语义色）
struct StressRing: View {
    @Environment(ThemeManager.self) private var theme
    let index: Int
    var size: CGFloat = 96

    var color: Color {
        switch StressTier(index: index) {
        case .low:  return theme.current.accent      // 低档随主题
        case .mid:  return SemanticPalette.warn      // 琥珀固定
        case .high: return SemanticPalette.alert     // 红固定
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.15), lineWidth: 9)
            Circle()
                .trim(from: 0, to: Double(index) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-125))
                .animation(.easeInOut(duration: 1), value: index)
            VStack(spacing: 1) {
                Text("\(index)")
                    .font(.system(size: size * 0.32, weight: .heavy))
                Text("压力指数")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 元气状态条（Grow 风格：渐变心情标语 + LIVE，随主题包切换）
struct MoodStrip: View {
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Text(theme.current.mood)
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(theme.current.gradient)   // 品牌双色渐变
            Text("LIVE")
                .font(.system(size: 8, weight: .semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
                .foregroundStyle(.secondary)
        }
    }
}

/// 指标行（心率 / 睡眠分 / 腕温…）
struct MetricRow: View {
    let key: String
    let value: String
    var badge: (text: String, isWarning: Bool)? = nil

    var body: some View {
        HStack {
            Text(key).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Spacer()
            if let badge {
                Text(badge.text)
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(badge.isWarning ? SemanticPalette.warn.opacity(0.18)
                                                : SemanticPalette.calm.opacity(0.16),
                                in: Capsule())
                    .foregroundStyle(badge.isWarning ? SemanticPalette.warn : SemanticPalette.calm)
            }
            Text(value).font(.system(size: 13, weight: .bold))
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// 足部免责声明（非医疗，PRD 合规要求）
struct DisclaimerFoot: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .padding(.top, 6)
    }
}
