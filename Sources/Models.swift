import SwiftUI
import Combine

// MARK: - 滚动模式
enum ScrollMode: String, Codable, CaseIterable, Identifiable {
    case voice = "声音读取"
    case fixedSpeed = "固定速度"
    case wpm = "每分钟字数"
    
    var id: String { rawValue }
}

// MARK: - 文件夹模型
struct ScriptFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
}

// MARK: - 脚本模型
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

// MARK: - 用户偏好设置（自动保存记录）
struct PromptSettings: Codable {
    var fontSize: Double = 26
    var textColorHex: String = "#FFFFFF"
    var highlightColorHex: String = "#FFD60A"
    var bgColorHex: String = "#000000"
    var bgOpacity: Double = 0.65
    var scrollMode: ScrollMode = .voice
    var fixedSpeed: Double = 45.0       // 像素/秒
    var wordsPerMinute: Double = 180.0  // 字/分钟
    var countdownSeconds: Int = 3       // 0, 3, 5, 10
    var isCameraMode: Bool = true       // true: 录像模式, false: 纯提词模式
    var isFrontCamera: Bool = true      // true: 前置, false: 后置
}

// MARK: - 颜色 Hex 转换工具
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
        ColorPreset(name: "亮黄", hex: "#FFD60A"),
        ColorPreset(name: "荧光绿", hex: "#30D158"),
        ColorPreset(name: "天蓝", hex: "#64D2FF"),
        ColorPreset(name: "珊瑚红", hex: "#FF453A"),
        ColorPreset(name: "纯黑", hex: "#000000")
    ]
    
    static let bgPresets: [ColorPreset] = [
        ColorPreset(name: "纯黑", hex: "#000000"),
        ColorPreset(name: "深灰", hex: "#1C1C1E"),
        ColorPreset(name: "深蓝", hex: "#0A192F"),
        ColorPreset(name: "墨绿", hex: "#0B2B26"),
        ColorPreset(name: "纯白", hex: "#FFFFFF")
    ]
}

// MARK: - 本地持久化仓库（保存脚本、文件夹与设置记录）
class ScriptStore: ObservableObject {
    @Published var folders: [ScriptFolder] = [] {
        didSet { saveFolders() }
    }
    @Published var scripts: [ScriptItem] = [] {
        didSet { saveScripts() }
    }
    @Published var settings: PromptSettings = PromptSettings() {
        didSet { saveSettings() }
    }
    
    private let foldersKey = "tp_folders_v2"
    private let scriptsKey = "tp_scripts_v2"
    private let settingsKey = "tp_settings_v2"
    
    init() {
        loadData()
        if folders.isEmpty && scripts.isEmpty {
            let defaultFolder = ScriptFolder(name: "默认脚本")
            folders = [defaultFolder]
            scripts = [
                ScriptItem(
                    folderId: defaultFolder.id,
                    title: "欢迎使用提词器 v2.0",
                    content: """
                    大家好，欢迎使用升级版提词器。
                    现在你可以自由切换录像模式和纯提词模式。
                    支持前置与后置摄像头一键翻转。
                    支持声音跟随读取、固定速度滚动以及按每分钟字数自动滚动。
                    点击右上角还可以随时切换横屏或竖屏，所有脚本和设置都会自动保存。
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
    
    // MARK: - 增删改查
    func addFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders.append(ScriptFolder(name: trimmed))
    }
    
    func deleteFolder(_ folder: ScriptFolder) {
        scripts.removeAll { $0.folderId == folder.id }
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
