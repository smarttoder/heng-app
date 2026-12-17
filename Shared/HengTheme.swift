import SwiftUI
import Observation

// MARK: - 主题包（F10）
/// 每套主题不止是主色，而是一套气质：双色渐变 + 心情标语 + 表盘元气状态条。
/// 健康语义色（中=琥珀 / 高=红、评分分级色）固定在 `SemanticPalette`，不随主题变化。
struct ThemePack: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var mood: String                 // 表盘元气状态条标语
    var accentHex: String            // 渐变主色
    var secondaryHex: String         // 渐变辅色
    var isCustom: Bool = false

    var accent: Color      { Color(hex: accentHex) }
    var secondary: Color   { Color(hex: secondaryHex) }
    /// 品牌渐变（元气标语、按钮、强调图形）
    var gradient: LinearGradient {
        LinearGradient(colors: [accent, secondary], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// 健康语义色：固定，不随主题 / 外观变化，避免误读状态
enum SemanticPalette {
    static let calm    = Color(hex: "35D0BA")   // 低压力 / 高分
    static let mid     = Color(hex: "7FD8C8")   // 一般
    static let warn    = Color(hex: "F2B84B")   // 中压力 / 低分（琥珀）
    static let alert   = Color(hex: "FF5C5C")   // 高压力 / 非常低（红）
}

/// 6 套 Grow 风格预设主题包 + 1 个自定义
enum ThemePacks {
    static let balance = ThemePack(id: "balance", name: "平衡 · 青绿", mood: "状态在线",
                                   accentHex: "35D0BA", secondaryHex: "4CA6FF")
    static let energy  = ThemePack(id: "energy",  name: "元气 · 黄粉", mood: "元气满满",
                                   accentHex: "FFC93D", secondaryHex: "FF6FA5")
    static let mint    = ThemePack(id: "mint",    name: "薄荷 · 软萌", mood: "今天很好",
                                   accentHex: "5ED68F", secondaryHex: "35C9C0")
    static let ocean   = ThemePack(id: "ocean",   name: "深海 · 蓝",   mood: "深潜恢复中",
                                   accentHex: "4CA6FF", secondaryHex: "7C6BD9")
    static let sunset  = ThemePack(id: "sunset",  name: "落日 · 橙",  mood: "元气满满",
                                   accentHex: "FF8A5C", secondaryHex: "FFB347")
    static let violet  = ThemePack(id: "violet",  name: "紫夜 · 紫",  mood: "今晚慢下来",
                                   accentHex: "9B7CFF", secondaryHex: "C89BFF")

    static let presets: [ThemePack] = [balance, energy, mint, ocean, sunset, violet]

    static func custom(accent: String, secondary: String, mood: String) -> ThemePack {
        ThemePack(id: "custom", name: "自定义", mood: mood,
                  accentHex: accent, secondaryHex: secondary, isCustom: true)
    }
}

/// 自定义色板 / 标语选项（P10）
enum CustomPalette {
    static let swatches = ["35D0BA", "5ED68F", "4CA6FF", "7C6BD9", "9B7CFF",
                           "FF6FA5", "FFC93D", "FF8A5C", "FF5C5C", "F5F7FA"]
    static let moods = ["元气满满", "状态在线", "今天很好", "慢慢来", "充满电了"]
}

// MARK: - 外观模式（F10 新增：白天 / 黑夜 / 自动）
enum AppearanceMode: String, CaseIterable, Codable {
    case auto, light, dark

    var label: String {
        switch self {
        case .auto:  return "自动"
        case .light: return "☀️ 白天"
        case .dark:  return "🌙 黑夜"
        }
    }

    /// 自动规则：06:00–18:00 浅色，其余深色（PRD F10）
    func resolved(at date: Date = .now) -> ColorScheme {
        switch self {
        case .light: return .light
        case .dark:  return .dark
        case .auto:
            let hour = Calendar.current.component(.hour, from: date)
            return (6..<18).contains(hour) ? .light : .dark
        }
    }
}

// MARK: - 主题与外观管理器（双端共享）
@Observable
final class ThemeManager {
    static let shared = ThemeManager()

    private static let themeKey = "heng.themePack"
    private static let appearanceKey = "heng.appearanceMode"
    private static let customKey = "heng.customTheme"

    private(set) var current: ThemePack
    private(set) var appearance: AppearanceMode
    /// 自定义主题的当前内容（主色 / 辅色 / 标语）
    private(set) var custom: ThemePack

    var onChange: ((ThemePack, AppearanceMode) -> Void)?   // 由 SyncService 订阅，双端同步

    private init() {
        let defaults = UserDefaults.standard
        let savedCustom = defaults.decode(ThemePack.self, forKey: Self.customKey)
            ?? ThemePacks.custom(accent: "35D0BA", secondary: "FF6FA5", mood: "充满电了")
        let savedId = defaults.string(forKey: Self.themeKey) ?? ThemePacks.balance.id
        current = ThemePacks.presets.first { $0.id == savedId } ?? savedCustom
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .auto
        custom = savedCustom
    }

    var scheme: ColorScheme { appearance.resolved() }

    // MARK: 主题
    func select(_ pack: ThemePack) {
        current = pack
        UserDefaults.standard.set(pack.id, forKey: Self.themeKey)
        UserDefaults.standard.encode(pack, forKey: Self.customKey, onlyIf: pack.isCustom)
        notify()
    }

    /// 编辑自定义主题：选取即应用（无需保存按钮，P10 交互）
    func editCustom(accent: String? = nil, secondary: String? = nil, mood: String? = nil) {
        var updated = custom
        if let accent { updated.accentHex = accent }
        if let secondary { updated.secondaryHex = secondary }
        if let mood { updated.mood = mood }
        custom = updated
        UserDefaults.standard.encode(updated, forKey: Self.customKey)
        select(updated)          // 选取即应用并同步
    }

    // MARK: 外观
    func setAppearance(_ mode: AppearanceMode) {
        appearance = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.appearanceKey)
        notify()
    }

    /// WatchConnectivity 收到对端同步时调用（静默落盘，不再回发）
    func applyRemote(pack: ThemePack?, appearance: AppearanceMode?) {
        if let pack {
            current = pack
            UserDefaults.standard.set(pack.id, forKey: Self.themeKey)
            UserDefaults.standard.encode(pack, forKey: Self.customKey, onlyIf: pack.isCustom)
            if pack.isCustom { custom = pack }
        }
        if let appearance {
            self.appearance = appearance
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
        }
    }

    private func notify() { onChange?(current, appearance) }
}

// MARK: - Color(hex:) 工具
extension Color {
    init(hex: String) {
        let cleaned = hex.replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r: Double, g: Double, b: Double
        if cleaned.count == 3 {
            r = Double((value >> 8 & 0xF) * 17) / 255
            g = Double((value >> 4 & 0xF) * 17) / 255
            b = Double((value & 0xF) * 17) / 255
        } else {
            r = Double(value >> 16 & 0xFF) / 255
            g = Double(value >> 8 & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        }
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - UserDefaults + Codable 小工具
extension UserDefaults {
    func encode<T: Encodable>(_ value: T, forKey key: String, onlyIf condition: Bool = true) {
        guard condition, let data = try? JSONEncoder().encode(value) else { return }
        set(data, forKey: key)
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
