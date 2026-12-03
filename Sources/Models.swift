import SwiftUI
import Combine

// MARK: - 主题配色（复刻高级暗黑琥珀金风格）
enum AppTheme {
    static let bg = Color(hex: "#0D0D0F")
    static let cardBg = Color(hex: "#1A1A1E")
    static let elevatedBg = Color(hex: "#25252A")
    static let accent = Color(hex: "#FF9F0A")
    static let accentSoft = Color(hex: "#FF9F0A").opacity(0.18)
    static let border = Color.white.opacity(0.08)
    static let liveRed = Color(hex: "#FF3B30")
    static let micGreen = Color(hex: "#30D158")
}

// MARK: - 工作模式（对应截图下拉菜单 4 种模式）
enum StudioMode: String, Codable, CaseIterable, Identifiable {
    case video = "视频录制"
    case teleprompter = "Teleprompter"
    case audio = "录音"
    case live = "直播"
    
    var id: String { rawValue }
    
    var iconName: String {
        switch self {
        case .video: return "video"
        case .teleprompter: return "text.alignleft"
        case .audio: return "mic"
        case .live: return "dot.radiowaves.left.and.right"
        }
    }
}

// MARK: - 滚动模式
enum ScrollMode: String, Codable, CaseIterable, Identifiable {
    case voice = "VOICEGLIDE"
    case fixedSpeed = "固定速度"
    case wpm = "每分钟字数"
    
    var id: String { rawValue }
}

// MARK: - 直播平台（抖音、视频号、YouTube、TikTok、自定义）
enum LivePlatform: String, Codable, CaseIterable, Identifiable {
    case douyin = "抖音"
    case wechat = "视频号"
    case youtube = "YouTube"
    case tiktok = "TikTok"
    case custom = "自定义 RTMP"
    
    var id: String { rawValue }
    
    var iconName: String {
        switch self {
        case .douyin: return "music.note"
        case .wechat: return "bubble.left.and.bubble.right.fill"
        case .youtube: return "play.rectangle.fill"
        case .tiktok: return "waveform"
        case .custom: return "antenna.radiowaves.left.and.right"
        }
    }
    
    var brandColorHex: String {
        switch self {
        case .douyin: return "#FE2C55"
        case .wechat: return "#07C160"
        case .youtube: return "#FF0000"
        case .tiktok: return "#25F4EE"
        case .custom: return "#FF9F0A"
        }
    }
    
    var defaultServerURL: String {
        switch self {
        case .douyin: return "rtmp://push-rtmp-l11.douyincdn.com/third"
        case .wechat: return "rtmp://livepush.weixin.qq.com/live"
        case .youtube: return "rtmp://a.rtmp.youtube.com/live2"
        case .tiktok: return "rtmp://push-rtmp-f5-tt.tiktokcdn.com/stage"
        case .custom: return "rtmp://"
        }
    }
    
    var guideHint: String {
        switch self {
        case .douyin:
            return "打开抖音直播伴侣或网页版开播后台，复制「服务器地址」与「串流密钥/推流码」填入下方。"
        case .wechat:
            return "登录微信「视频号助手」-> 直播管理 -> 创建直播，选择推流开播，复制 RTMP 地址与推流码。"
        case .youtube:
            return "打开 YouTube Studio -> 直播，复制「直播网址 (rtmp://a.rtmp.youtube.com/live2)」和「直播密钥」。"
        case .tiktok:
            return "在 TikTok LIVE 后台或 LIVE Studio 获取 RTMP Server URL 与 Stream Key 并填入下方。"
        case .custom:
            return "输入任意标准 RTMP / RTMPS 推流服务器地址和推流密钥。"
        }
    }
}

struct LiveStreamConfig: Codable, Hashable {
    var platform: LivePlatform
    var serverURL: String
    var streamKey: String
    
    var fullURL: String {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return base }
        if base.hasSuffix("/") { return base + key }
        return base + "/" + key
    }
}

// MARK: - 文件夹与脚本模型
struct ScriptFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
}

struct ScriptItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var folderId: UUID?
    var title: String
    var content: String
    var updatedAt: Date = Date()
    
    var characterCount: Int {
        content.filter { !$0.isWhitespace && !$0.isNewline }.count
    }
}

// MARK: - 全局设置（自动本地持久化）
struct PromptSettings: Codable {
    var studioMode: StudioMode = .video
    var fontSize: Double = 30
    var textColorHex: String = "#FFFFFF"
    var highlightColorHex: String = "#FFD60A"
    var bgColorHex: String = "#000000"
    var bgOpacity: Double = 0.55
    var scrollMode: ScrollMode = .voice
    var fixedSpeed: Double = 48.0
    var wordsPerMinute: Double = 180.0
    var countdownSeconds: Int = 3
    var isFrontCamera: Bool = true
    var isOrientationLocked: Bool = false
    var mirrorText: Bool = false
    
    // 直播参数
    var selectedLivePlatform: LivePlatform = .douyin
    var liveBitrateKbps: Int = 2500
    var liveResolution720p: Bool = true
    var liveConfigs: [String: LiveStreamConfig] = [:]
    
    func config(for platform: LivePlatform) -> LiveStreamConfig {
        if let existing = liveConfigs[platform.rawValue] {
            return existing
        }
        return LiveStreamConfig(platform: platform, serverURL: platform.defaultServerURL, streamKey: "")
    }
    
    mutating func setConfig(_ config: LiveStreamConfig) {
        liveConfigs[config.platform.rawValue] = config
    }
}

// MARK: - 颜色工具
extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: UInt64
        switch hex.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (255, 255, 255)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: 1)
    }
}

struct ColorPreset: Identifiable {
    let id = UUID()
    let name: String
    let hex: String
    var color: Color { Color(hex: hex) }
    
    static let textPresets: [ColorPreset] = [
        ColorPreset(name: "纯白", hex: "#FFFFFF"),
        ColorPreset(name: "琥珀黄", hex: "#FFD60A"),
        ColorPreset(name: "荧光绿", hex: "#30D158"),
        ColorPreset(name: "天蓝", hex: "#64D2FF"),
        ColorPreset(name: "珊瑚红", hex: "#FF453A"),
        ColorPreset(name: "纯黑", hex: "#000000")
    ]
    
    static let bgPresets: [ColorPreset] = [
        ColorPreset(name: "纯黑", hex: "#000000"),
        ColorPreset(name: "深炭灰", hex: "#1C1C1E"),
        ColorPreset(name: "午夜蓝", hex: "#0A192F"),
        ColorPreset(name: "深墨绿", hex: "#0B2B26"),
        ColorPreset(name: "纯白", hex: "#FFFFFF")
    ]
}

// MARK: - 本地数据仓库
class ScriptStore: ObservableObject {
    @Published var folders: [ScriptFolder] = [] { didSet { saveFolders() } }
    @Published var scripts: [ScriptItem] = [] { didSet { saveScripts() } }
    @Published var settings: PromptSettings = PromptSettings() { didSet { saveSettings() } }
    @Published var activeScriptForStudio: ScriptItem? = nil
    
    private let foldersKey = "tp_folders_v3"
    private let scriptsKey = "tp_scripts_v3"
    private let settingsKey = "tp_settings_v3"
    
    init() {
        loadData()
        if scripts.isEmpty {
            scripts = [
                ScriptItem(
                    folderId: nil,
                    title: "演示脚本",
                    content: """
                    大家好，欢迎来到今天的直播与口播演示。
                    你可以在右上角自由切换视频录制、纯提词、录音以及直播模式。
                    支持抖音、视频号、YouTube 和 TikTok 一键推流开播。
                    开启 VoiceGlide 语音跟随后，字幕会根据你的语速自动平滑滚动。
                    拖动提词框左下角可以移动位置，拖动右下角可以自由缩放大小。
                    """
                )
            ]
        }
    }
    
    private func loadData() {
        if let data = UserDefaults.standard.data(forKey: foldersKey),
           let decoded = try? JSONDecoder().decode([ScriptFolder].self, from: data) {
            self.folders = decoded
        }
        if let data = UserDefaults.standard.data(forKey: scriptsKey),
           let decoded = try? JSONDecoder().decode([ScriptItem].self, from: data) {
            self.scripts = decoded
        }
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(PromptSettings.self, from: data) {
            self.settings = decoded
        }
    }
    
    private func saveFolders() {
        if let data = try? JSONEncoder().encode(folders) {
            UserDefaults.standard.set(data, forKey: foldersKey)
        }
    }
    
    private func saveScripts() {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: scriptsKey)
        }
    }
    
    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
    
    func addFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders.append(ScriptFolder(name: trimmed))
    }
    
    func deleteFolder(_ folder: ScriptFolder) {
        for i in scripts.indices where scripts[i].folderId == folder.id {
            scripts[i].folderId = nil
        }
        folders.removeAll { $0.id == folder.id }
    }
    
    func addScript(title: String, content: String, folderId: UUID?) -> ScriptItem {
        let item = ScriptItem(folderId: folderId, title: title.isEmpty ? "未命名脚本" : title, content: content)
        scripts.insert(item, at: 0)
        return item
    }
    
    func updateScript(_ script: ScriptItem) {
        if let idx = scripts.firstIndex(where: { $0.id == script.id }) {
            var updated = script
            updated.updatedAt = Date()
            scripts[idx] = updated
        }
    }
    
    func deleteScript(_ script: ScriptItem) {
        scripts.removeAll { $0.id == script.id }
    }
}
