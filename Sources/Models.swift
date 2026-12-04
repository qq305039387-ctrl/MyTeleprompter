import SwiftUI
import Combine

enum AppTheme {
    static let bg = Color(hex: "#0A0A0C")
    static let cardBg = Color(hex: "#151519")
    static let elevatedBg = Color(hex: "#202026")
    static let accent = Color(hex: "#F5A623")
    static let accentSoft = Color(hex: "#F5A623").opacity(0.15)
    static let border = Color.white.opacity(0.09)
    static let liveRed = Color(hex: "#FF3B30")
    static let micGreen = Color(hex: "#32D74B")
    static let textSecondary = Color.white.opacity(0.58)
}

enum VideoQuality: String, Codable, CaseIterable, Identifiable {
    case hd1080p = "1080P 高清"
    case uhd4k = "4K 超清"
    var id: String { rawValue }
}

enum StudioMode: String, Codable, CaseIterable, Identifiable {
    case video = "录像"
    case teleprompter = "纯提词"
    case audio = "录音"
    case live = "直播"
    var id: String { rawValue }
    var iconName: String {
        switch self {
        case .video: return "video.fill"
        case .teleprompter: return "text.alignleft"
        case .audio: return "mic.fill"
        case .live: return "dot.radiowaves.left.and.right"
        }
    }
}

enum ScrollMode: String, Codable, CaseIterable, Identifiable {
    case voice = "声控跟随"
    case fixedSpeed = "固定速度"
    case wpm = "按字数/分"
    var id: String { rawValue }
}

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
        case .custom: return "#F5A623"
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
        case .douyin: return "打开抖音直播伴侣或网页版开播后台，复制「服务器地址」与「串流密钥/推流码」填入下方。"
        case .wechat: return "登录微信「视频号助手」-> 直播管理 -> 创建直播，选择推流开播，复制 RTMP 地址与推流码。"
        case .youtube: return "打开 YouTube Studio -> 直播，复制「直播网址」和「直播密钥」。"
        case .tiktok: return "在 TikTok LIVE 后台或 LIVE Studio 获取 RTMP Server URL 与 Stream Key 并填入下方。"
        case .custom: return "输入任意标准 RTMP / RTMPS 推流服务器地址和推流密钥。"
        }
    }
}

struct LiveStreamConfig: Codable, Hashable {
    var platform: LivePlatform
    var serverURL: String
    var streamKey: String
}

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
    var characterCount: Int { content.filter { !$0.isWhitespace && !$0.isNewline }.count }
    func estimatedDurationText(wpm: Double) -> String {
        let totalSec = Int((Double(characterCount) / max(60, wpm)) * 60.0)
        if totalSec < 60 { return "约 \(max(1, totalSec))秒" }
        return "约 \(totalSec / 60)分\(totalSec % 60)秒"
    }
}

struct PromptSettings: Codable {
    var studioMode: StudioMode = .video
    var videoQuality: VideoQuality = .hd1080p
    var fontSize: Double = 28
    var textColorHex: String = "#FFFFFF"
    var highlightColorHex: String = "#F5A623"
    var bgColorHex: String = "#000000"
    var bgOpacity: Double = 0.50
    var scrollMode: ScrollMode = .voice
    var fixedSpeed: Double = 45.0
    var wordsPerMinute: Double = 180.0
    var countdownSeconds: Int = 3
    var isFrontCamera: Bool = true
    var isOrientationLocked: Bool = false
    var mirrorText: Bool = false
    var showCompositionGrid: Bool = false
    var showReadingGuide: Bool = true
    var showEyeContactDot: Bool = true
    
    var selectedLivePlatform: LivePlatform = .douyin
    var liveBitrateKbps: Int = 2500
    var liveResolution720p: Bool = true
    var liveConfigs: [String: LiveStreamConfig] = [:]
    
    func config(for platform: LivePlatform) -> LiveStreamConfig {
        liveConfigs[platform.rawValue] ?? LiveStreamConfig(platform: platform, serverURL: platform.defaultServerURL, streamKey: "")
    }
    mutating func setConfig(_ config: LiveStreamConfig) { liveConfigs[config.platform.rawValue] = config }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: UInt64
        switch hex.count {
        case 6: (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (r, g, b) = (255, 255, 255)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: 1)
    }
}

struct ColorPreset: Identifiable {
    let id = UUID(); let name: String; let hex: String
    var color: Color { Color(hex: hex) }
    static let textPresets: [ColorPreset] = [
        ColorPreset(name: "纯白", hex: "#FFFFFF"), ColorPreset(name: "琥珀金", hex: "#F5A623"),
        ColorPreset(name: "暖米白", hex: "#F3E5AB"), ColorPreset(name: "清凉蓝", hex: "#7DD3FC"),
        ColorPreset(name: "柔嫩绿", hex: "#86EFAC"), ColorPreset(name: "纯黑", hex: "#000000")
    ]
    static let bgPresets: [ColorPreset] = [
        ColorPreset(name: "纯黑", hex: "#000000"), ColorPreset(name: "深炭灰", hex: "#18181B"),
        ColorPreset(name: "深海蓝", hex: "#0F172A"), ColorPreset(name: "深墨绿", hex: "#06201B"),
        ColorPreset(name: "纯白", hex: "#FFFFFF")
    ]
}

class ScriptStore: ObservableObject {
    @Published var folders: [ScriptFolder] = [] { didSet { saveFolders() } }
    @Published var scripts: [ScriptItem] = [] { didSet { saveScripts() } }
    @Published var settings: PromptSettings = PromptSettings() { didSet { saveSettings() } }
    @Published var activeScriptForStudio: ScriptItem? = nil
    
    private let foldersKey = "tp_folders_v10"
    private let scriptsKey = "tp_scripts_v10"
    private let settingsKey = "tp_settings_v10"
    
    init() {
        loadData()
        if scripts.isEmpty {
            scripts = [
                ScriptItem(
                    folderId: nil,
                    title: "纯净稳定版演示脚本",
                    content: """
                    大家好，这是全新重构的纯净原生提词器。
                    现在已经彻底恢复苹果原生相机和录像管线，打开秒出画面，不发热、不闪退。
                    切换到后置镜头时，底部会出现变焦档位按钮，也支持双指在画面上直接捏合缩放。
                    语音跟随会一行一行平滑往下推进，不会再出现整段跳过的问题。
                    """
                )
            ]
        }
    }
    
    private func loadData() {
        if let d = UserDefaults.standard.data(forKey: foldersKey), let dec = try? JSONDecoder().decode([ScriptFolder].self, from: d) { self.folders = dec }
        if let d = UserDefaults.standard.data(forKey: scriptsKey), let dec = try? JSONDecoder().decode([ScriptItem].self, from: d) { self.scripts = dec }
        if let d = UserDefaults.standard.data(forKey: settingsKey), let dec = try? JSONDecoder().decode(PromptSettings.self, from: d) { self.settings = dec }
    }
    private func saveFolders() { if let d = try? JSONEncoder().encode(folders) { UserDefaults.standard.set(d, forKey: foldersKey) } }
    private func saveScripts() { if let d = try? JSONEncoder().encode(scripts) { UserDefaults.standard.set(d, forKey: scriptsKey) } }
    private func saveSettings() { if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: settingsKey) } }
    
    func addFolder(name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { folders.append(ScriptFolder(name: t)) }
    }
    func deleteFolder(_ folder: ScriptFolder) {
        for i in scripts.indices where scripts[i].folderId == folder.id { scripts[i].folderId = nil }
        folders.removeAll { $0.id == folder.id }
    }
    func addScript(title: String, content: String, folderId: UUID?) -> ScriptItem {
        let item = ScriptItem(folderId: folderId, title: title.isEmpty ? "未命名脚本" : title, content: content)
        scripts.insert(item, at: 0); return item
    }
    func updateScript(_ script: ScriptItem) {
        if let idx = scripts.firstIndex(where: { $0.id == script.id }) {
            var u = script; u.updatedAt = Date(); scripts[idx] = u
        }
    }
    func deleteScript(_ script: ScriptItem) { scripts.removeAll { $0.id == script.id } }
}
