import SwiftUI
import UIKit

enum SettingsFocusSection {
    case all, text, color, scroll
}

struct TeleprompterView: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var engine = TeleprompterEngine()
    
    @State var script: ScriptItem
    @State private var isEditing = false
    @State private var showSettings = false
    @State private var showModeMenu = false
    @State private var showLiveConfig = false
    
    // 悬浮提词框拖拽移动 & 缩放状态（复刻 IMG_6915 左右下角橙色手柄）
    @State private var boxOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var boxHeight: CGFloat = 250
    @State private var resizeStartHeight: CGFloat = 250
    
    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isPurePrompter = (store.settings.studioMode == .teleprompter)
            let isCameraVisible = (store.settings.studioMode == .video || store.settings.studioMode == .live)
            
            ZStack {
                // 1. 背景层
                if isCameraVisible {
                    CameraPreview(session: engine.captureSession)
                        .ignoresSafeArea()
                } else {
                    Color(hex: store.settings.bgColorHex)
                        .ignoresSafeArea()
                }
                
                // 2. 主交互层
                if isPurePrompter {
                    pureTeleprompterLayout(geo: geo)
                } else {
                    cameraStudioLayout(geo: geo, isLandscape: isLandscape)
                }
                
                // 3. 模式切换下拉毛玻璃菜单（复刻 IMG_6915）
                if showModeMenu {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation { showModeMenu = false } }
                    
                    VStack {
                        HStack {
                            Spacer()
                            modeDropdownMenu
                                .padding(.trailing, 18)
                                .padding(.top, 56)
                        }
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                }
                
                // 4. 可视倒计时大字遮罩
                if engine.countdownValue > 0 {
                    ZStack {
                        Color.black.opacity(0.55).ignoresSafeArea()
                        Text("\(engine.countdownValue)")
                            .font(.system(size: 130, weight: .bold, design: .rounded))
                            .foregroundColor(AppTheme.accent)
                            .shadow(radius: 12)
                    }
                }
            }
        }
        .onAppear {
            engine.scriptText = script.content
            syncCameraForCurrentMode()
        }
        .onDisappear {
            engine.stopAll()
            engine.stopCamera()
            script.content = engine.scriptText
            store.updateScript(script)
            AppDelegate.orientationLock = .allButUpsideDown
        }
        .onChange(of: store.settings.studioMode) { _ in
            engine.stopAll()
            syncCameraForCurrentMode()
        }
        .sheet(isPresented: $showSettings) {
            PromptSettingsSheet(initialSection: .all)
                .environmentObject(store)
        }
        .sheet(isPresented: $showLiveConfig) {
            LivePlatformConfigSheet(platform: store.settings.selectedLivePlatform)
                .environmentObject(store)
        }
    }
    
    // MARK: - 相机 / 直播 / 录音 悬浮工作台（复刻 IMG_6915.PNG）
    private func cameraStudioLayout(geo: GeometryProxy, isLandscape: Bool) -> some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                Button(action: { dismiss() }) {
                    Image(systemName: "chevron.left")
                        .font(.title3.bold())
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                }
                
                Spacer()
                
                // 直播中状态徽章（显示平台 + 时长 + 实时码率）
                if store.settings.studioMode == .live {
                    Button(action: { showLiveConfig = true }) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(engine.isLiveStreaming ? AppTheme.liveRed : AppTheme.accent)
                                .frame(width: 8, height: 8)
                            Text(engine.isLiveStreaming
                                 ? "\(store.settings.selectedLivePlatform.rawValue) · \(formatElapsed(engine.liveElapsedSeconds)) · \(Int(engine.liveBitrateKbps))k"
                                 : "\(store.settings.selectedLivePlatform.rawValue) 推流")
                                .font(.caption.bold())
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                
                Spacer()
                
                // 横竖屏切换
                Button(action: toggleOrientation) {
                    Image(systemName: "rotate.right")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
                
                // 模式切换按钮
                Button(action: { withAnimation(.spring(response: 0.25)) { showModeMenu.toggle() } }) {
                    HStack(spacing: 6) {
                        Image(systemName: store.settings.studioMode.iconName)
                        Text(store.settings.studioMode.rawValue)
                            .font(.subheadline.bold())
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(AppTheme.accent, in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            
            // 可移动 + 可缩放悬浮提词框
            ZStack(alignment: .bottom) {
                prompterTextBox(height: boxHeight, bgOpacity: store.settings.bgOpacity)
                
                // 左下角移动手柄 + 右下角缩放手柄（复刻 IMG_6915）
                HStack {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(AppTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .gesture(
                            DragGesture()
                                .onChanged { val in
                                    boxOffset = CGSize(
                                        width: dragStartOffset.width + val.translation.width,
                                        height: dragStartOffset.height + val.translation.height
                                    )
                                }
                                .onEnded { _ in dragStartOffset = boxOffset }
                        )
                    
                    Spacer()
                    
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(AppTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .gesture(
                            DragGesture()
                                .onChanged { val in
                                    boxHeight = min(geo.size.height * 0.65, max(140, resizeStartHeight + val.translation.height))
                                }
                                .onEnded { _ in resizeStartHeight = boxHeight }
                        )
                }
                .padding(6)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .offset(boxOffset)
            
            Spacer()
            
            // 底部控制台（复刻 IMG_6915 三层结构）
            VStack(spacing: 12) {
                // 第一行：播放、VoiceGlide开关、实时麦克风绿色音量条、翻转摄像头
                HStack(spacing: 12) {
                    Button(action: { engine.toggleScrolling(settings: store.settings) }) {
                        Image(systemName: engine.isScrolling ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundColor(.white)
                            .frame(width: 46, height: 46)
                            .background(Color.black.opacity(0.65), in: Circle())
                    }
                    
                    Button(action: {
                        store.settings.scrollMode = (store.settings.scrollMode == .voice) ? .fixedSpeed : .voice
                        engine.updateSpeedLive(settings: store.settings)
                    }) {
                        Image(systemName: "waveform.and.person.filled")
                            .font(.title3)
                            .foregroundColor(store.settings.scrollMode == .voice ? AppTheme.accent : .white)
                            .frame(width: 46, height: 46)
                            .background(Color.black.opacity(0.65), in: Circle())
                            .overlay(
                                Circle().stroke(store.settings.scrollMode == .voice ? AppTheme.accent : Color.clear, lineWidth: 1.5)
                            )
                    }
                    
                    // 实时麦克风音量条
                    VStack(spacing: 4) {
                        Text(engine.statusMessage == "就绪" ? "iPhone 麦克风" : engine.statusMessage)
                            .font(.caption)
                            .foregroundColor(.white)
                            .lineLimit(1)
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.28))
                                Capsule()
                                    .fill(AppTheme.micGreen)
                                    .frame(width: max(8, barGeo.size.width * CGFloat(engine.micLevel)))
                                    .animation(.linear(duration: 0.08), value: engine.micLevel)
                            }
                        }
                        .frame(height: 6)
                    }
                    .frame(maxWidth: .infinity)
                    
                    Button(action: {
                        engine.flipCamera()
                        store.settings.isFrontCamera = engine.isFrontCamera
                    }) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.title3)
                            .foregroundColor(.white)
                            .frame(width: 46, height: 46)
                            .background(Color.black.opacity(0.65), in: Circle())
                    }
                }
                .padding(.horizontal, 16)
                
                // 第二行：滚动速度滑块胶囊（慢走 -> 奔跑）
                HStack(spacing: 12) {
                    Image(systemName: "figure.walk")
                        .foregroundColor(.white)
                    Slider(value: $store.settings.fixedSpeed, in: 15...150, step: 5) { _ in
                        engine.updateSpeedLive(settings: store.settings)
                    }
                    .tint(AppTheme.accent)
                    Image(systemName: "figure.run")
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.black.opacity(0.75), in: Capsule())
                .padding(.horizontal, 16)
                
                // 第三行：底部功能胶囊 + 醒目琥珀色主按钮（上线/录制/录音）
                HStack(spacing: 10) {
                    dockIconButton("camera") { showSettings = true }
                    dockIconButton("mic") {
                        if store.settings.studioMode == .live {
                            showLiveConfig = true
                        } else {
                            showSettings = true
                        }
                    }
                    dockIconButton("clock") {
                        let cycle = [0, 3, 5, 10]
                        if let idx = cycle.firstIndex(of: store.settings.countdownSeconds) {
                            store.settings.countdownSeconds = cycle[(idx + 1) % cycle.count]
                        } else {
                            store.settings.countdownSeconds = 3
                        }
                        engine.statusMessage = store.settings.countdownSeconds == 0 ? "倒计时关闭" : "倒计时 \(store.settings.countdownSeconds) 秒"
                    }
                    dockIconButton(isEditing ? "checkmark" : "square.and.pencil", highlighted: isEditing) {
                        isEditing.toggle()
                        if !isEditing {
                            script.content = engine.scriptText
                            store.updateScript(script)
                        }
                    }
                    
                    Button(action: { engine.triggerPrimaryAction(settings: store.settings) }) {
                        Text(primaryActionTitle)
                            .font(.headline.bold())
                            .foregroundColor(isPrimaryActive ? .white : .black)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(isPrimaryActive ? AppTheme.liveRed : AppTheme.accent, in: Capsule())
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.85), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                .padding(.horizontal, 16)
            }
            .padding(.bottom, isLandscape ? 8 : 20)
        }
    }
    
    // MARK: - 纯 Teleprompter 全屏提词界面（复刻 IMG_6913.PNG）
    private func pureTeleprompterLayout(geo: GeometryProxy) -> some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack {
                    Button(action: { dismiss() }) {
                        Image(systemName: "chevron.left")
                            .font(.title3.bold())
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    Spacer()
                    Button(action: { withAnimation { showModeMenu.toggle() } }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.2.squarepath")
                            Text("切换模式").font(.subheadline.bold())
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(AppTheme.accent, in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                
                prompterTextBox(height: geo.size.height - 210, bgOpacity: 0)
                    .padding(.horizontal, 12)
                
                Spacer()
            }
            
            // 底部毛玻璃控制卡片（复刻 IMG_6913.PNG）
            VStack(spacing: 14) {
                HStack(spacing: 24) {
                    ForEach(ScrollMode.allCases) { mode in
                        Button(action: {
                            store.settings.scrollMode = mode
                            engine.updateSpeedLive(settings: store.settings)
                        }) {
                            Text(mode.rawValue)
                                .font(.subheadline.bold())
                                .foregroundColor(store.settings.scrollMode == mode ? AppTheme.accent : .white.opacity(0.65))
                        }
                    }
                }
                
                HStack(spacing: 18) {
                    dockIconButton(isEditing ? "checkmark" : "square.and.pencil", highlighted: isEditing) {
                        isEditing.toggle()
                        if !isEditing {
                            script.content = engine.scriptText
                            store.updateScript(script)
                        }
                    }
                    Button(action: { showSettings = true }) {
                        Text("大小")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(width: 42, height: 42)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    
                    Spacer()
                    
                    Button(action: { engine.resetProgress() }) {
                        Image(systemName: "backward.end.fill").font(.title3).foregroundColor(.white)
                    }
                    Button(action: { engine.toggleScrolling(settings: store.settings) }) {
                        Image(systemName: engine.isScrolling ? "pause.fill" : "play.fill")
                            .font(.title)
                            .foregroundColor(.white)
                    }
                    Button(action: {
                        engine.currentLineIndex = min(max(0, engine.scriptLines.count - 1), engine.currentLineIndex + 1)
                    }) {
                        Image(systemName: "forward.end.fill").font(.title3).foregroundColor(.white)
                    }
                    
                    Spacer()
                    
                    dockIconButton("mic", highlighted: store.settings.scrollMode == .voice) {
                        store.settings.scrollMode = .voice
                    }
                    dockIconButton("gearshape") { showSettings = true }
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
    }
    
    // MARK: - 提词文本区
    @ViewBuilder
    private func prompterTextBox(height: CGFloat, bgOpacity: Double) -> some View {
        if isEditing {
            TextEditor(text: $engine.scriptText)
                .font(.system(size: 18))
                .scrollContentBackground(.hidden)
                .background(Color.black.opacity(0.82))
                .foregroundColor(.white)
                .cornerRadius(16)
                .frame(height: height)
        } else {
            ZStack {
                if store.settings.scrollMode == .voice {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .center, spacing: 14) {
                                ForEach(Array(engine.scriptLines.enumerated()), id: \.offset) { index, line in
                                    Text(line)
                                        .font(.system(size: store.settings.fontSize, weight: index == engine.currentLineIndex ? .bold : .medium))
                                        .multilineTextAlignment(.center)
                                        .foregroundColor(
                                            index < engine.currentLineIndex
                                                ? Color.white.opacity(0.42)
                                                : (index == engine.currentLineIndex ? Color(hex: store.settings.highlightColorHex) : Color(hex: store.settings.textColorHex))
                                        )
                                        .frame(maxWidth: .infinity)
                                        .id(index)
                                        .onTapGesture { engine.currentLineIndex = index }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 24)
                        }
                        .onChange(of: engine.currentLineIndex) { newIdx in
                            withAnimation(.easeInOut(duration: 0.3)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                } else {
                    GeometryReader { inner in
                        Text(engine.scriptText)
                            .font(.system(size: store.settings.fontSize, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .foregroundColor(Color(hex: store.settings.textColorHex))
                            .lineSpacing(10)
                            .frame(width: inner.size.width - 24)
                            .padding(12)
                            .offset(y: (inner.size.height * 0.3) - engine.scrollOffset)
                    }
                    .clipped()
                    .gesture(
                        DragGesture().onChanged { val in
                            engine.scrollOffset = max(0, engine.scrollOffset - val.translation.height * 0.18)
                        }
                    )
                }
            }
            .frame(height: height)
            .background(Color(hex: store.settings.bgColorHex).opacity(bgOpacity))
            .cornerRadius(16)
            .scaleEffect(x: store.settings.mirrorText ? -1 : 1, y: 1)
        }
    }
    
    // MARK: - 下拉模式菜单（复刻 IMG_6915.PNG）
    private var modeDropdownMenu: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(StudioMode.allCases) { mode in
                Button(action: {
                    store.settings.studioMode = mode
                    withAnimation { showModeMenu = false }
                }) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.subheadline.bold())
                            .opacity(store.settings.studioMode == mode ? 1 : 0)
                            .foregroundColor(.white)
                        Image(systemName: mode.iconName)
                            .font(.body)
                            .frame(width: 24)
                            .foregroundColor(.white)
                        Text(mode.rawValue)
                            .font(.body.weight(.medium))
                            .foregroundColor(.white)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
        .frame(width: 220)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }
    
    private func dockIconButton(_ icon: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(highlighted ? AppTheme.accent : .white)
                .frame(width: 42, height: 42)
                .background(Color.white.opacity(0.12), in: Circle())
        }
    }
    
    private var isPrimaryActive: Bool {
        engine.isRecording || engine.isLiveStreaming || engine.liveState == .connecting
    }
    
    private var primaryActionTitle: String {
        switch store.settings.studioMode {
        case .live: return isPrimaryActive ? "下播" : "上线"
        case .video: return isPrimaryActive ? "停止" : "录制"
        case .audio: return isPrimaryActive ? "停止" : "录音"
        case .teleprompter: return engine.isScrolling ? "暂停" : "开始"
        }
    }
    
    private func syncCameraForCurrentMode() {
        if store.settings.studioMode == .video || store.settings.studioMode == .live {
            engine.startCamera(front: store.settings.isFrontCamera)
        } else {
            engine.stopCamera()
        }
    }
    
    private func formatElapsed(_ sec: Int) -> String {
        String(format: "%02d:%02d", sec / 60, sec % 60)
    }
    
    private func toggleOrientation() {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let currentlyLandscape = windowScene.interfaceOrientation.isLandscape
        let targetMask: UIInterfaceOrientationMask = currentlyLandscape ? .portrait : .landscapeRight
        AppDelegate.orientationLock = targetMask
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: targetMask)) { _ in }
        if !store.settings.isOrientationLocked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                AppDelegate.orientationLock = .allButUpsideDown
            }
        }
    }
}

// MARK: - 综合设置弹窗
struct PromptSettingsSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    let initialSection: SettingsFocusSection
    
    var body: some View {
        NavigationStack {
            Form {
                if initialSection == .all || initialSection == .scroll {
                    Section("滚动驱动与语速") {
                        Picker("模式", selection: $store.settings.scrollMode) {
                            ForEach(ScrollMode.allCases) { m in Text(m.rawValue).tag(m) }
                        }
                        .pickerStyle(.segmented)
                        
                        if store.settings.scrollMode == .fixedSpeed {
                            VStack(alignment: .leading) {
                                Text("固定速度: \(Int(store.settings.fixedSpeed))")
                                Slider(value: $store.settings.fixedSpeed, in: 15...150, step: 5).tint(AppTheme.accent)
                            }
                        } else if store.settings.scrollMode == .wpm {
                            VStack(alignment: .leading) {
                                Text("每分钟字数 (WPM): \(Int(store.settings.wordsPerMinute)) 字/分")
                                Slider(value: $store.settings.wordsPerMinute, in: 80...360, step: 10).tint(AppTheme.accent)
                            }
                        } else {
                            Text("VoiceGlide 会实时监听你的语音并自动推进台词。")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                
                if initialSection == .all || initialSection == .text {
                    Section("文本与镜像") {
                        VStack(alignment: .leading) {
                            Text("字体大小: \(Int(store.settings.fontSize)) pt")
                            Slider(value: $store.settings.fontSize, in: 16...54, step: 1).tint(AppTheme.accent)
                        }
                        Toggle("镜像翻转文字（适配专业分光镜提词器）", isOn: $store.settings.mirrorText)
                            .tint(AppTheme.accent)
                    }
                }
                
                if initialSection == .all || initialSection == .color {
                    Section("颜色与透明度") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("字体颜色")
                            HStack(spacing: 14) {
                                ForEach(ColorPreset.textPresets) { p in
                                    Circle().fill(p.color).frame(width: 28, height: 28)
                                        .overlay(Circle().stroke(Color.gray, lineWidth: 1))
                                        .overlay(store.settings.textColorHex == p.hex ? Image(systemName: "checkmark").font(.caption).foregroundColor(p.hex == "#FFFFFF" ? .black : .white) : nil)
                                        .onTapGesture { store.settings.textColorHex = p.hex }
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("背景颜色")
                            HStack(spacing: 14) {
                                ForEach(ColorPreset.bgPresets) { p in
                                    Circle().fill(p.color).frame(width: 28, height: 28)
                                        .overlay(Circle().stroke(Color.gray, lineWidth: 1))
                                        .overlay(store.settings.bgColorHex == p.hex ? Image(systemName: "checkmark").font(.caption).foregroundColor(p.hex == "#FFFFFF" ? .black : .white) : nil)
                                        .onTapGesture { store.settings.bgColorHex = p.hex }
                                }
                            }
                        }
                        VStack(alignment: .leading) {
                            Text("背景透明度: \(Int(store.settings.bgOpacity * 100))%")
                            Slider(value: $store.settings.bgOpacity, in: 0.0...1.0, step: 0.05).tint(AppTheme.accent)
                        }
                    }
                }
                
                if initialSection == .all {
                    Section("直播平台切换") {
                        Picker("当前直播平台", selection: $store.settings.selectedLivePlatform) {
                            ForEach(LivePlatform.allCases) { p in Text(p.rawValue).tag(p) }
                        }
                    }
                }
            }
            .navigationTitle("提词器设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(AppTheme.accent)
                }
            }
        }
    }
}
