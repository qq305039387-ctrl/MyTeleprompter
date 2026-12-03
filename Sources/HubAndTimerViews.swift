import SwiftUI

// MARK: - 中心页面（四大模式快捷入口 + 抖音/视频号/YouTube/TikTok 一键开播）
struct HubCenterView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var editingPlatform: LivePlatform? = nil
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("创作中心")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                    
                    // 四大拍摄模式快捷卡片
                    VStack(alignment: .leading, spacing: 12) {
                        Text("快速开始")
                            .font(.headline)
                            .foregroundColor(.gray)
                        
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(StudioMode.allCases) { mode in
                                Button(action: {
                                    store.settings.studioMode = mode
                                    if let first = store.scripts.first {
                                        store.activeScriptForStudio = first
                                    }
                                }) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Image(systemName: mode.iconName)
                                            .font(.title2)
                                            .foregroundColor(AppTheme.accent)
                                            .frame(width: 42, height: 42)
                                            .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                                        Text(mode.rawValue)
                                            .font(.headline)
                                            .foregroundColor(.white)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                                    .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
                                }
                            }
                        }
                    }
                    
                    // 直播平台直连管理（抖音、视频号、YouTube、TikTok）
                    VStack(alignment: .leading, spacing: 12) {
                        Text("直播推流平台")
                            .font(.headline)
                            .foregroundColor(.gray)
                        
                        ForEach(LivePlatform.allCases) { platform in
                            let cfg = store.settings.config(for: platform)
                            let configured = !cfg.streamKey.trimmingCharacters(in: .whitespaces).isEmpty
                            
                            HStack(spacing: 14) {
                                Image(systemName: platform.iconName)
                                    .font(.title3.bold())
                                    .foregroundColor(Color(hex: platform.brandColorHex))
                                    .frame(width: 44, height: 44)
                                    .background(Color(hex: platform.brandColorHex).opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                                
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(platform.rawValue)
                                        .font(.headline)
                                        .foregroundColor(.white)
                                    Text(configured ? "已配置推流码 · 点击开播" : "未配置推流码 · 点击设置")
                                        .font(.caption)
                                        .foregroundColor(configured ? AppTheme.micGreen : .gray)
                                }
                                
                                Spacer()
                                
                                Button(action: { editingPlatform = platform }) {
                                    Text("配置")
                                        .font(.caption.bold())
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(AppTheme.elevatedBg, in: Capsule())
                                        .foregroundColor(.white)
                                }
                                
                                Button(action: {
                                    store.settings.selectedLivePlatform = platform
                                    store.settings.studioMode = .live
                                    if let first = store.scripts.first {
                                        store.activeScriptForStudio = first
                                    }
                                }) {
                                    Text("开播")
                                        .font(.caption.bold())
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 6)
                                        .background(AppTheme.accent, in: Capsule())
                                        .foregroundColor(.black)
                                }
                            }
                            .padding(14)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
                        }
                    }
                    
                    Spacer(minLength: 90)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .sheet(item: $editingPlatform) { platform in
                LivePlatformConfigSheet(platform: platform)
                    .environmentObject(store)
            }
        }
    }
}

// MARK: - 单个直播平台推流配置页
struct LivePlatformConfigSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    let platform: LivePlatform
    
    @State private var serverURL: String = ""
    @State private var streamKey: String = ""
    
    var body: some View {
        NavigationStack {
            Form {
                Section("平台说明") {
                    Text(platform.guideHint)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                
                Section("RTMP 推流参数") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("服务器地址 (Server URL)").font(.caption).foregroundColor(.gray)
                        TextField("rtmp://...", text: $serverURL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("推流码 / 串流密钥 (Stream Key)").font(.caption).foregroundColor(.gray)
                        TextField("粘贴推流密钥", text: $streamKey)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                }
                
                Section("画质与码率") {
                    Picker("推流分辨率", selection: $store.settings.liveResolution720p) {
                        Text("720P 流畅（推荐）").tag(true)
                        Text("1080P 高清").tag(false)
                    }
                    Picker("视频码率", selection: $store.settings.liveBitrateKbps) {
                        Text("1500 kbps").tag(1500)
                        Text("2500 kbps（推荐）").tag(2500)
                        Text("4000 kbps").tag(4000)
                        Text("6000 kbps").tag(6000)
                    }
                }
            }
            .navigationTitle("\(platform.rawValue) 直播设置")
            .onAppear {
                let cfg = store.settings.config(for: platform)
                serverURL = cfg.serverURL
                streamKey = cfg.streamKey
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.settings.setConfig(LiveStreamConfig(platform: platform, serverURL: serverURL, streamKey: streamKey))
                        store.settings.selectedLivePlatform = platform
                        dismiss()
                    }
                    .foregroundColor(AppTheme.accent)
                }
            }
        }
    }
}

// MARK: - 可视计时器页面（独立口播倒计时 + 开拍倒计时设置）
struct VisualTimerView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var targetSeconds: Int = 60
    @State private var remainingSeconds: Int = 60
    @State private var isRunning = false
    @State private var timer: Timer? = nil
    
    var progress: Double {
        guard targetSeconds > 0 else { return 0 }
        return Double(remainingSeconds) / Double(targetSeconds)
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                HStack {
                    Text("可视计时器")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                
                // 圆形可视进度环
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.1), lineWidth: 16)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(remainingSeconds <= 10 ? AppTheme.liveRed : AppTheme.accent, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: progress)
                    
                    VStack(spacing: 6) {
                        Text(formatTime(remainingSeconds))
                            .font(.system(size: 54, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                        Text(isRunning ? "计时中" : "点击下方开始")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                }
                .frame(width: 230, height: 230)
                
                // 快捷时长选择
                HStack(spacing: 10) {
                    ForEach([30, 60, 120, 180, 300], id: \.self) { sec in
                        Button(action: {
                            stopTimer()
                            targetSeconds = sec
                            remainingSeconds = sec
                        }) {
                            Text(sec >= 60 ? "\(sec / 60)分" : "\(sec)秒")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(targetSeconds == sec ? AppTheme.accent : AppTheme.cardBg, in: Capsule())
                                .foregroundColor(targetSeconds == sec ? .black : .white)
                        }
                    }
                }
                
                // 开始/重置按钮
                HStack(spacing: 20) {
                    Button(action: {
                        stopTimer()
                        remainingSeconds = targetSeconds
                    }) {
                        Text("重置")
                            .font(.headline)
                            .frame(width: 110, height: 50)
                            .background(AppTheme.cardBg, in: Capsule())
                            .foregroundColor(.white)
                    }
                    
                    Button(action: {
                        isRunning ? stopTimer() : startTimer()
                    }) {
                        Text(isRunning ? "暂停" : "开始计时")
                            .font(.headline)
                            .frame(width: 150, height: 50)
                            .background(AppTheme.accent, in: Capsule())
                            .foregroundColor(.black)
                    }
                }
                
                // 开拍前倒计时全局设置
                VStack(alignment: .leading, spacing: 10) {
                    Text("录制 / 直播前可视倒计时")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                    Picker("倒计时", selection: $store.settings.countdownSeconds) {
                        Text("关闭").tag(0)
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                        Text("10 秒").tag(10)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(16)
                .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 18)
                
                Spacer()
            }
            .background(AppTheme.bg.ignoresSafeArea())
        }
    }
    
    private func startTimer() {
        if remainingSeconds == 0 { remainingSeconds = targetSeconds }
        isRunning = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            if remainingSeconds > 0 {
                remainingSeconds -= 1
            } else {
                stopTimer()
            }
        }
    }
    
    private func stopTimer() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }
    
    private func formatTime(_ sec: Int) -> String {
        String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}

// MARK: - 设置页面（复刻 IMG_6914.PNG 暗黑卡片 + 琥珀图标风格）
struct AppSettingsView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var searchText = ""
    @State private var showTextSheet = false
    @State private var showColorSheet = false
    @State private var showVoiceSheet = false
    @State private var editingPlatform: LivePlatform? = nil
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Spacer()
                        Text("设置")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                    }
                    .padding(.top, 8)
                    
                    // 搜索栏
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundColor(.gray)
                        TextField("搜索", text: $searchText).foregroundColor(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(AppTheme.elevatedBg, in: Capsule())
                    
                    sectionHeader("播放")
                    
                    settingsRow(icon: "textformat.size", title: "文本", subtitle: "\(Int(store.settings.fontSize)) pt") {
                        showTextSheet = true
                    }
                    settingsRow(icon: "paintbrush.fill", title: "颜色", subtitle: "字体与背景") {
                        showColorSheet = true
                    }
                    settingsRow(icon: "waveform.and.person.filled", title: "VoiceGlide", subtitle: store.settings.scrollMode.rawValue, showDot: store.settings.scrollMode == .voice) {
                        showVoiceSheet = true
                    }
                    
                    sectionHeader("方向")
                    
                    HStack(spacing: 14) {
                        iconBadge("lock.rotation")
                        Text("锁定方向")
                            .font(.body.weight(.medium))
                            .foregroundColor(.white)
                        Spacer()
                        Toggle("", isOn: $store.settings.isOrientationLocked)
                            .labelsHidden()
                            .tint(AppTheme.accent)
                    }
                    .padding(14)
                    .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
                    
                    sectionHeader("直播")
                    
                    ForEach(LivePlatform.allCases) { platform in
                        let hasKey = !store.settings.config(for: platform).streamKey.isEmpty
                        settingsRow(icon: platform.iconName, title: "\(platform.rawValue) 推流", subtitle: hasKey ? "已就绪" : "未配置", showDot: hasKey) {
                            editingPlatform = platform
                        }
                    }
                    
                    Spacer(minLength: 100)
                }
                .padding(.horizontal, 18)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .sheet(isPresented: $showTextSheet) { PromptSettingsSheet(initialSection: .text).environmentObject(store) }
            .sheet(isPresented: $showColorSheet) { PromptSettingsSheet(initialSection: .color).environmentObject(store) }
            .sheet(isPresented: $showVoiceSheet) { PromptSettingsSheet(initialSection: .scroll).environmentObject(store) }
            .sheet(item: $editingPlatform) { p in LivePlatformConfigSheet(platform: p).environmentObject(store) }
        }
    }
    
    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundColor(.gray)
            .padding(.leading, 4)
            .padding(.top, 4)
    }
    
    private func iconBadge(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .semibold))
            .foregroundColor(AppTheme.accent)
            .frame(width: 40, height: 40)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }
    
    private func settingsRow(icon: String, title: String, subtitle: String = "", showDot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                iconBadge(icon)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundColor(.white)
                Spacer()
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                if showDot {
                    Circle().fill(AppTheme.accent).frame(width: 8, height: 8)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundColor(.gray)
            }
            .padding(14)
            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
        }
    }
}
