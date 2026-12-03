import SwiftUI
import Combine

// MARK: - 前卫大胆视觉主题
enum AppTheme {
    static let bg = Color(hex: "#07070A")
    static let cardBg = Color(hex: "#13131A")
    static let elevatedBg = Color(hex: "#1E1E28")
    static let accent = Color(hex: "#CCFF00")       // 酸性荧光绿
    static let cyberCyan = Color(hex: "#00F0FF")    // 电光青
    static let neonPink = Color(hex: "#FF2A85")     // 霓虹洋红（美颜）
    static let neonPurple = Color(hex: "#BF5AF2")   // 赛博电光紫（换脸）
    static let accentSoft = Color(hex: "#CCFF00").opacity(0.16)
    static let border = Color.white.opacity(0.10)
    static let liveRed = Color(hex: "#FF2A5F")
    static let micGreen = Color(hex: "#00FF88")
    
    static var heroGradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: "#CCFF00"), Color(hex: "#00F0FF")],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - 性能档位（针对 iPhone 15 Pro Max / 12 Pro 自适应控温）
enum PerformanceTier: String, Codable, CaseIterable, Identifiable {
    case eco720p30 = "省电 720P·30帧"
    case balanced1080p30 = "均衡 1080P·30帧"
    case pro1080p60 = "丝滑 1080P·60帧"
    
    var id: String { rawValue }
    
    var width: Int {
        switch self {
        case .eco720p30: return 720
        case .balanced1080p30, .pro1080p60: return 1080
        }
    }
    
    var height: Int {
        switch self {
        case .eco720p30: return 1280
        case .balanced1080p30, .pro1080p60: return 1920
        }
    }
    
    var targetFPS: Int32 {
        switch self {
        case .eco720p30, .balanced1080p30: return 30
        case .pro1080p60: return 60
        }
    }
}

// MARK: - 实时换脸与隐私遮挡设置
enum FaceSwapMode: String, Codable, CaseIterable, Identifiable {
    case off = "关闭"
    case photoSwap = "照片换脸"
    case faceBlur = "人脸柔焦"
    case mosaic = "隐私马赛克"
    
    var id: String { rawValue }
}

struct FaceSwapSettings: Codable, Equatable {
    var mode: FaceSwapMode = .off
    var opacity: Double = 0.92          // 融合透明度 0.3...1.0
    var scaleAdjust: Double = 1.08      // 脸部贴合大小微调 0.8...1.4
    var verticalOffset: Double = 0.0    // 上下位置微调 -0.2...0.2
    var feather: Double = 0.38          // 边缘羽化融合 0.1...0.7
    var colorMatch: Double = 0.55       // 肤色亮度自动适配 0...1
    var maskIntensity: Double = 0.65    // 模糊/马赛克强度 0.2...1.0
    
    var isEnabled: Bool { mode != .off }
}

// MARK: - 实时变声器设置（零延迟原生 DSP，同步写入录像与直播）
enum VoicePreset: String, Codable, CaseIterable, Identifiable {
    case original = "原声"
    case uncle = "磁力大叔"
    case loli = "甜美萝莉"
    case broadcaster = "播音男神"
    case electronic = "赛博电音"
    case robot = "机械人声"
    case custom = "自定义"
    
    var id: String { rawValue }
    
    var defaultParams: (pitch: Double, reverb: Double, bass: Double, distortion: Double) {
        switch self {
        case .original:    return (0.0, 0.0, 0.0, 0.0)
        case .uncle:       return (-3.8, 0.12, 8.0, 0.0)
        case .loli:        return (5.5, 0.08, -4.0, 0.0)
        case .broadcaster: return (-1.2, 0.18, 6.0, 0.0)
        case .electronic:  return (2.0, 0.35, 3.0, 0.25)
        case .robot:       return (-2.5, 0.28, -2.0, 0.65)
        case .custom:      return (0.0, 0.0, 0.0, 0.0)
        }
    }
}

struct VoiceChangerSettings: Codable, Equatable {
    var isEnabled: Bool = false
    var preset: VoicePreset = .original
    var pitchSemitones: Double = 0.0    // -12 ... +12 半音
    var reverbMix: Double = 0.0         // 0 ... 1
    var bassBoost: Double = 0.0         // -12 ... +12 dB
    var distortionMix: Double = 0.0     // 0 ... 1
    var monitorEarback: Bool = false    // 耳返监听（仅戴耳机时开启）
    
    var isActive: Bool {
        isEnabled && (abs(pitchSemitones) > 0.05 || reverbMix > 0.02 || abs(bassBoost) > 0.5 || distortionMix > 0.02)
    }
    
    mutating func applyPreset(_ newPreset: VoicePreset) {
        preset = newPreset
        if newPreset == .original {
            isEnabled = false
            pitchSemitones = 0
            reverbMix = 0
            bassBoost = 0
            distortionMix = 0
            return
        }
        isEnabled = true
        guard newPreset != .custom else { return }
        let p = newPreset.defaultParams
        pitchSemitones = p.pitch
        reverbMix = p.reverb
        bassBoost = p.bass
        distortionMix = p.distortion
    }
}

// MARK: - 美颜预设与参数
enum BeautyPreset: String, Codable, CaseIterable, Identifiable {
    case original = "原图"
    case natural = "自然"
    case fresh = "清透"
    case vibrant = "元气"
    case liveWhite = "直播冷白"
    case custom = "自定义"
    
    var id: String { rawValue }
    
    var defaultValues: (smooth: Double, whiten: Double, rosy: Double, slimFace: Double, bigEyes: Double) {
        switch self {
        case .original:  return (0.0, 0.0, 0.0, 0.0, 0.0)
        case .natural:   return (0.35, 0.25, 0.20, 0.20, 0.15)
        case .fresh:     return (0.50, 0.45, 0.15, 0.30, 0.25)
        case .vibrant:   return (0.45, 0.35, 0.50, 0.25, 0.30)
        case .liveWhite: return (0.65, 0.65, 0.25, 0.40, 0.35)
        case .custom:    return (0.35, 0.25, 0.20, 0.20, 0.15)
        }
    }
}

struct BeautySettings: Codable, Equatable {
    var preset: BeautyPreset = .natural
    var smooth: Double = 0.35
    var whiten: Double = 0.25
    var rosy: Double = 0.20
    var slimFace: Double = 0.20
    var bigEyes: Double = 0.15
    
    var isEnabled: Bool {
        smooth > 0.01 || whiten > 0.01 || rosy > 0.01 || slimFace > 0.01 || bigEyes > 0.01
    }
    
    mutating func applyPreset(_ newPreset: BeautyPreset) {
        preset = newPreset
        guard newPreset != .custom else { return }
        let v = newPreset.defaultValues
        smooth = v.smooth
        whiten = v.whiten
        rosy = v.rosy
        slimFace = v.slimFace
        bigEyes = v.bigEyes
    }
}

// MARK: - 工作模式
enum StudioMode: String, Codable, CaseIterable, Identifiable {
    case video = "视频录制"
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
    case voice = "VOICEGLIDE"
    case fixedSpeed = "固定速度"
    case wpm = "每分钟字数"
    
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
        case .custom: return "#CCFF00"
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

// MARK: - 全局设置（自动本地持久化）
struct PromptSettings: Codable {
    var studioMode: StudioMode = .video
    var performanceTier: PerformanceTier = .balanced1080p30
    var fontSize: Double = 30
    var textColorHex: String = "#FFFFFF"
    var highlightColorHex: String = "#CCFF00"
    var bgColorHex: String = "#000000"
    var bgOpacity: Double = 0.55
    var scrollMode: ScrollMode = .voice
    var fixedSpeed: Double = 48.0
    var wordsPerMinute: Double = 180.0
    var countdownSeconds: Int = 3
    var isFrontCamera: Bool = true
    var isOrientationLocked: Bool = false
    var mirrorText: Bool = false
    
    var showCompositionGrid: Bool = false
    var showReadingGuide: Bool = true
    var showEyeContactDot: Bool = true
    var showPerformanceHUD: Bool = true
    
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
        ColorPreset(name: "荧光绿", hex: "#CCFF00"),
        ColorPreset(name: "电光青", hex: "#00F0FF"),
        ColorPreset(name: "琥珀黄", hex: "#FFD60A"),
        ColorPreset(name: "霓虹粉", hex: "#FF2A85"),
        ColorPreset(name: "纯黑", hex: "#000000")
    ]
    
    static let bgPresets: [ColorPreset] = [
        ColorPreset(name: "黑曜石", hex: "#000000"),
        ColorPreset(name: "深炭灰", hex: "#16161D"),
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
    
    private let foldersKey = "tp_folders_v6"
    private let scriptsKey = "tp_scripts_v6"
    private let settingsKey = "tp_settings_v6"
    
    init() {
        loadData()
        if scripts.isEmpty {
            scripts = [
                ScriptItem(
                    folderId: nil,
                    title: "v6.0 换脸变声全能演示",
                    content: """
                    欢迎使用 v6.0 旗舰版实时换脸变声提词器。
                    点击右侧一级菜单的「换脸」按钮，可以从相册选一张脸部照片实时贴合，或开启柔焦与马赛克保护隐私。
                    点击「变声」按钮，可以零延迟切换磁力大叔、甜美萝莉、播音男神或赛博电音，而且不影响语音跟随识别的准确度。
                    顶部还会实时显示当前帧率与控温状态，确保 iPhone 15 Pro Max 长时间录像直播依然稳如泰山。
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
    
    private func saveFolders() {
        if let data = try? JSONEncoder().encode(folders) { UserDefaults.standard.set(data, forKey: foldersKey) }
    }
    private func saveScripts() {
        if let data = try? JSONEncoder().encode(scripts) { UserDefaults.standard.set(data, forKey: scriptsKey) }
    }
    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: settingsKey) }
    }
    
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
    func deleteScript(_ script: ScriptItem) {
        scripts.removeAll { $0.id == script.id }
    }
}
