import SwiftUI
import Combine

// MARK: - 极简影棚暗黑美学（克制高级：深炭黑 + 香槟琥珀金 + 纯白点亮 + 录制红）
enum AppTheme {
    static let bg = Color(hex: "#0A0A0C")
    static let cardBg = Color(hex: "#151519")
    static let elevatedBg = Color(hex: "#202026")
    static let accent = Color(hex: "#F5A623")       // 香槟琥珀金（唯一主强调色）
    static let accentSoft = Color(hex: "#F5A623").opacity(0.15)
    static let border = Color.white.opacity(0.09)
    static let liveRed = Color(hex: "#FF3B30")      // 仅用于录制 / 直播状态
    static let micGreen = Color(hex: "#32D74B")     // 仅用于收音电平
    static let textSecondary = Color.white.opacity(0.58)
}

// MARK: - 性能档位
enum PerformanceTier: String, Codable, CaseIterable, Identifiable {
    case eco720p30 = "720P·30"
    case balanced1080p30 = "1080P·30"
    case pro1080p60 = "1080P·60"
    
    var id: String { rawValue }
    
    var width: Int { self == .eco720p30 ? 720 : 1080 }
    var height: Int { self == .eco720p30 ? 1280 : 1920 }
    var targetFPS: Int32 { self == .pro1080p60 ? 60 : 30 }
}

// MARK: - 实时换脸与隐私遮挡
enum FaceSwapMode: String, Codable, CaseIterable, Identifiable {
    case off = "关闭"
    case photoSwap = "照片换脸"
    case faceBlur = "柔焦遮脸"
    case mosaic = "马赛克"
    
    var id: String { rawValue }
}

struct FaceSwapSettings: Codable, Equatable {
    var mode: FaceSwapMode = .off
    var opacity: Double = 0.90
    var scaleAdjust: Double = 1.06
    var verticalOffset: Double = 0.0
    var feather: Double = 0.42
    var colorMatch: Double = 0.60
    var maskIntensity: Double = 0.65
    
    var isEnabled: Bool { mode != .off }
}

// MARK: - 实时变声器
enum VoicePreset: String, Codable, CaseIterable, Identifiable {
    case original = "原声"
    case uncle = "磁力大叔"
    case loli = "甜美萝莉"
    case broadcaster = "播音腔"
    case electronic = "电音"
    case robot = "机械人"
    case custom = "自定义"
    
    var id: String { rawValue }
    
    var defaultParams: (pitch: Double, reverb: Double, bass: Double, distortion: Double) {
        switch self {
        case .original:    return (0.0, 0.0, 0.0, 0.0)
        case .uncle:       return (-3.5, 0.10, 7.0, 0.0)
        case .loli:        return (5.0, 0.06, -3.5, 0.0)
        case .broadcaster: return (-1.0, 0.14, 5.5, 0.0)
        case .electronic:  return (2.0, 0.30, 2.5, 0.22)
        case .robot:       return (-2.2, 0.25, -2.0, 0.60)
        case .custom:      return (0.0, 0.0, 0.0, 0.0)
        }
    }
}

struct VoiceChangerSettings: Codable, Equatable {
    var isEnabled: Bool = false
    var preset: VoicePreset = .original
    var pitchSemitones: Double = 0.0
    var reverbMix: Double = 0.0
    var bassBoost: Double = 0.0
    var distortionMix: Double = 0.0
    var monitorEarback: Bool = false
    
    var isActive: Bool {
        isEnabled && (abs(pitchSemitones) > 0.05 || reverbMix > 0.02 || abs(bassBoost) > 0.5 || distortionMix > 0.02)
    }
    
    mutating func applyPreset(_ newPreset: VoicePreset) {
        preset = newPreset
        if newPreset == .original {
            isEnabled = false; pitchSemitones = 0; reverbMix = 0; bassBoost = 0; distortionMix = 0
            return
        }
        isEnabled = true
        guard newPreset != .custom else { return }
        let p = newPreset.defaultParams
        pitchSemitones = p.pitch; reverbMix = p.reverb; bassBoost = p.bass; distortionMix = p.distortion
    }
}

// MARK: - 自然质感美颜预设（v7.0：分区肤质保留 + 曲线提亮 + 细腻微调）
enum BeautyPreset: String, Codable, CaseIterable, Identifiable {
    case original = "原图"
    case natural = "自然裸肌"
    case studio = "质感打光"
    case fresh = "清透亮肤"
    case vibrant = "气色元气"
    case custom = "自定义"
    
    var id: String { rawValue }
    
    var defaultValues: (smooth: Double, whiten: Double, rosy: Double, sharpen: Double, slimFace: Double, bigEyes: Double) {
        switch self {
        case .original: return (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        case .natural:  return (0.28, 0.18, 0.15, 0.25, 0.15, 0.10)
        case .studio:   return (0.38, 0.32, 0.18, 0.35, 0.22, 0.15)
        case .fresh:    return (0.45, 0.48, 0.12, 0.30, 0.25, 0.18)
        case .vibrant:  return (0.35, 0.26, 0.40, 0.28, 0.20, 0.22)
        case .custom:   return (0.28, 0.18, 0.15, 0.25, 0.15, 0.10)
        }
    }
}

struct BeautySettings: Codable, Equatable {
    var preset: BeautyPreset = .natural
    var smooth: Double = 0.28     // 细腻磨皮（保留纹理，不糊背景）
    var whiten: Double = 0.18     // 曲线提亮（保护高光，不发灰）
    var rosy: Double = 0.15       // 面部气色（仅作用于人脸，不染背景墙）
    var sharpen: Double = 0.25    // 五官立体清晰度（保留眉眼睫毛锐度）
    var slimFace: Double = 0.15   // 自然微瘦脸（不拉变形）
    var bigEyes: Double = 0.10    // 自然微大眼
    
    var isEnabled: Bool {
        smooth > 0.01 || whiten > 0.01 || rosy > 0.01 || sharpen > 0.01 || slimFace > 0.01 || bigEyes > 0.01
    }
    
    mutating func applyPreset(_ newPreset: BeautyPreset) {
        preset = newPreset
        guard newPreset != .custom else { return }
        let v = newPreset.defaultValues
        smooth = v.smooth; whiten = v.whiten; rosy = v.rosy
        sharpen = v.sharpen; slimFace = v.slimFace; bigEyes = v.bigEyes
    }
}

// MARK: - 工作模式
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

// MARK: - 滚动模式
enum ScrollMode: String, Codable, CaseIterable, Identifiable {
    case voice = "声控跟随"
    case fixedSpeed = "固定速度"
    case wpm = "按字数/分"
    
    var id: String { rawValue }
}

// MARK: - 直播平台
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
    
    func estimatedDurationText(wpm: Double) -> String {
        let safeWpm = max(60, wpm)
        let totalSec = Int((Double(characterCount) / safeWpm) * 60.0)
        if totalSec < 60 { return "约 \(max(1, totalSec))秒" }
        return "约 \(totalSec / 60)分\(totalSec % 60)秒"
    }
}

// MARK: - 全局设置
struct PromptSettings: Codable {
    var studioMode: StudioMode = .video
    var performanceTier: PerformanceTier = .balanced1080p30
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
    var showPerformanceHUD: Bool = false
    
    var beauty: BeautySettings = BeautySettings()
    var faceSwap: FaceSwapSettings = FaceSwapSettings()
    var voiceChanger: VoiceChangerSettings = VoiceChangerSettings()
    
    var selectedLivePlatform: LivePlatform = .douyin
    var liveBitrateKbps: Int = 2500
    var liveResolution720p: Bool = true
    var liveConfigs: [String: LiveStreamConfig] = [:]
    
    func config(for platform: LivePlatform) -> LiveStreamConfig {
        if let existing = liveConfigs[platform.rawValue] { return existing }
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
        case 6: (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (r, g, b) = (255, 255, 255)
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
        ColorPreset(name: "琥珀金", hex: "#F5A623"),
        ColorPreset(name: "暖米白", hex: "#F3E5AB"),
        ColorPreset(name: "清凉蓝", hex: "#7DD3FC"),
        ColorPreset(name: "柔嫩绿", hex: "#86EFAC"),
        ColorPreset(name: "纯黑", hex: "#000000")
    ]
    
    static let bgPresets: [ColorPreset] = [
        ColorPreset(name: "纯黑", hex: "#000000"),
        ColorPreset(name: "深炭灰", hex: "#18181B"),
        ColorPreset(name: "深海蓝", hex: "#0F172A"),
        ColorPreset(name: "深墨绿", hex: "#06201B"),
        ColorPreset(name: "纯白", hex: "#FFFFFF")
    ]
}

// MARK: - 本地持久化仓库
class ScriptStore: ObservableObject {
    @Published var folders: [ScriptFolder] = [] { didSet { saveFolders() } }
    @Published var scripts: [ScriptItem] = [] { didSet { saveScripts() } }
    @Published var settings: PromptSettings = PromptSettings() { didSet { saveSettings() } }
    @Published var activeScriptForStudio: ScriptItem? = nil
    
    private let foldersKey = "tp_folders_v7"
    private let scriptsKey = "tp_scripts_v7"
    private let settingsKey = "tp_settings_v7"
    
    init() {
        loadData()
        if scripts.isEmpty {
            scripts = [
                ScriptItem(
                    folderId: nil,
                    title: "口播测试脚本",
                    content: """
                    大家好，欢迎来到今天的视频分享。
                    现在语音跟随已经升级为连续字词加拼音双重校验，不会再出现误跳和滚动过快的问题。
                    画面美颜也重构为分区质感算法，只柔化脸部皮肤，背景和五官细节依然清晰自然。
                    右侧精简为五大一级入口，点击即可展开调节，用完可以一键收起，整个画面非常清爽。
                    """
                )
            ]
        }
    }
    
    private func loadData() {
        if let data = UserDefaults.standard.data(forKey: foldersKey),
           let decoded = try? JSONDecoder().decode([ScriptFolder].self, from: data) { self.folders = decoded }
        if let data = UserDefaults.standard.data(forKey: scriptsKey),
           let decoded = try? JSONDecoder().decode([ScriptItem].self, from: data) { self.scripts = decoded }
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(PromptSettings.self, from: data) { self.settings = decoded }
    }
    
    private func saveFolders() { if let d = try? JSONEncoder().encode(folders) { UserDefaults.standard.set(d, forKey: foldersKey) } }
    private func saveScripts() { if let d = try? JSONEncoder().encode(scripts) { UserDefaults.standard.set(d, forKey: scriptsKey) } }
    private func saveSettings() { if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: settingsKey) } }
    
    func addFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders.append(ScriptFolder(name: trimmed))
    }
    func deleteFolder(_ folder: ScriptFolder) {
        for i in scripts.indices where scripts[i].folderId == folder.id { scripts[i].folderId = nil }
        folders.removeAll { $0.id == folder.id }
    }
    func addScript(title: String, content: String, folderId: UUID?) -> ScriptItem {
        let item = ScriptItem(folderId: folderId, title: title.isEmpty ? "未命名脚本" : title, content: content)
        scripts.insert(item, at: 0)
        return item
    }
    func updateScript(_ script: ScriptItem) {
        if let idx = scripts.firstIndex(where: { $0.id == script.id }) {
            var updated = script; updated.updatedAt = Date(); scripts[idx] = updated
        }
    }
    func deleteScript(_ script: ScriptItem) { scripts.removeAll { $0.id == script.id } }
}
