import SwiftUI
import UIKit

enum ActiveInlinePanel: Equatable {
    case none
    case beauty
    case font
    case speed
    case style
}

struct TeleprompterView: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var engine = TeleprompterEngine()
    
    @State var script: ScriptItem
    @State private var isEditing = false
    @State private var showModeMenu = false
    @State private var showLiveConfig = false
    @State private var showOCRScanner = false
    
    // v5.0 新增：右侧一级参数侧边栏（可收缩隐藏）+ 内联调节条 + 纯净模式
    @State private var isSideDockExpanded: Bool = true
    @State private var activePanel: ActiveInlinePanel = .none
    @State private var isCleanMode: Bool = false
    
    // 悬浮提词框拖拽移动 & 缩放状态
    @State private var boxOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var boxHeight: CGFloat = 230
    @State private var resizeStartHeight: CGFloat = 230
    
    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isCameraVisible = (store.settings.studioMode == .video || store.settings.studioMode == .live)
            
            ZStack {
                // 1. 背景层（Metal 实时美颜预览）
                if isCameraVisible {
                    CameraPreview(engine: engine)
                        .ignoresSafeArea()
                } else {
                    Color(hex: store.settings.bgColorHex)
                        .ignoresSafeArea()
                }
                
                // 2. 九宫格构图辅助线（点亮时显示）
                if isCameraVisible && store.settings.showCompositionGrid {
                    CompositionGridOverlay()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                
                // 3. 顶部前置镜头眼神焦点提示点（帮你自然看镜头）
                if isCameraVisible && store.settings.showEyeContactDot && !isLandscape {
                    VStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(AppTheme.accent)
                                .frame(width: 7, height: 7)
                                .shadow(color: AppTheme.accent, radius: 5)
                            Text("看镜头")
                                .font(.system(size: 10, weight: .black))
                                .foregroundColor(AppTheme.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(.top, 2)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
                
                // 4. 主工作台层
                VStack(spacing: 0) {
                    // 顶部极简导航栏
                    if !isCleanMode {
                        topBar
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                    } else {
                        // 纯净模式下仅保留右上角退出纯净按钮
                        HStack {
                            Spacer()
                            Button(action: { withAnimation { isCleanMode = false } }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "eye.fill")
                                    Text("恢复界面").font(.caption.bold())
                                }
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(AppTheme.accent, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    }
                    
                    // 悬浮提词框（双击快速暂停/继续）
                    ZStack(alignment: .bottom) {
                        prompterTextBox(
                            height: store.settings.studioMode == .teleprompter ? (geo.size.height - 230) : boxHeight,
                            bgOpacity: store.settings.studioMode == .teleprompter ? 0.0 : store.settings.bgOpacity
                        )
                        
                        if store.settings.studioMode != .teleprompter && !isCleanMode {
                            HStack {
                                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                                    .font(.system(size: 14, weight: .black))
                                    .foregroundColor(AppTheme.accent)
                                    .frame(width: 34, height: 34)
                                    .background(Color.black.opacity(0.7), in: Circle())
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
                                    .font(.system(size: 14, weight: .black))
                                    .foregroundColor(AppTheme.cyberCyan)
                                    .frame(width: 34, height: 34)
                                    .background(Color.black.opacity(0.7), in: Circle())
                                    .gesture(
                                        DragGesture()
                                            .onChanged { val in
                                                boxHeight = min(geo.size.height * 0.65, max(130, resizeStartHeight + val.translation.height))
                                            }
                                            .onEnded { _ in resizeStartHeight = boxHeight }
                                    )
                            }
                            .padding(6)
                        }
                    }
                    .padding(.horizontal, isSideDockExpanded && !isCleanMode ? 10 : 12)
                    .padding(.trailing, isSideDockExpanded && !isCleanMode ? 54 : 0)
                    .padding(.top, 8)
                    .offset(boxOffset)
                    
                    Spacer()
                    
                    // 5. 一级菜单内联实时调节面板（展开时显示在底部上方）
                    if activePanel != .none && !isCleanMode {
                        inlineParameterDrawer
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    
                    // 6. 底部主控胶囊（播放 + 音量条 + 醒目主按钮）
                    if !isCleanMode {
                        bottomControlDock(isLandscape: isLandscape)
                            .padding(.bottom, isLandscape ? 8 : 18)
                    }
                }
                
                // 7. 右侧可收缩/隐藏一级参数悬浮菜单（点亮即变色）
                if !isCleanMode {
                    HStack {
                        Spacer()
                        collapsibleSideDock
                            .padding(.trailing, 8)
                    }
                }
                
                // 8. 模式切换下拉菜单
                if showModeMenu {
                    Color.black.opacity(0.3).ignoresSafeArea()
                        .onTapGesture { withAnimation { showModeMenu = false } }
                    VStack {
                        HStack {
                            Spacer()
                            modeDropdownMenu.padding(.trailing, 16).padding(.top, 56)
                        }
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                }
                
                // 9. 可视倒计时大字遮罩
                if engine.countdownValue > 0 {
                    ZStack {
                        Color.black.opacity(0.6).ignoresSafeArea()
                        Text("\(engine.countdownValue)")
                            .font(.system(size: 136, weight: .black, design: .monospaced))
                            .foregroundColor(AppTheme.accent)
                            .shadow(color: AppTheme.accent.opacity(0.6), radius: 18)
                    }
                }
            }
        }
        .onAppear {
            engine.scriptText = script.content
            engine.currentBeautySettings = store.settings.beauty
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
        .onChange(of: store.settings.beauty) { newBeauty in
            engine.currentBeautySettings = newBeauty
        }
        .sheet(isPresented: $showLiveConfig) {
            LivePlatformConfigSheet(platform: store.settings.selectedLivePlatform)
                .environmentObject(store)
        }
        .sheet(isPresented: $showOCRScanner) {
            OCRScannerView { extracted in
                engine.scriptText = extracted
                engine.resetProgress()
                script.content = extracted
                store.updateScript(script)
                engine.statusMessage = "已通过拍照提取文字"
            }
        }
    }
    
    // MARK: - 顶部极简栏
    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left")
                    .font(.headline.bold())
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            
            // 直播平台状态或预计时长徽章
            if store.settings.studioMode == .live {
                Button(action: { showLiveConfig = true }) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(engine.isLiveStreaming ? AppTheme.liveRed : AppTheme.accent)
                            .frame(width: 8, height: 8)
                        Text(engine.isLiveStreaming
                             ? "\(store.settings.selectedLivePlatform.rawValue) · \(formatElapsed(engine.liveElapsedSeconds)) · \(Int(engine.liveBitrateKbps))k"
                             : "\(store.settings.selectedLivePlatform.rawValue) 推流设置")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                }
            } else {
                Text(script.estimatedDurationText(wpm: store.settings.wordsPerMinute))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(AppTheme.cyberCyan)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.55), in: Capsule())
            }
            
            Spacer()
            
            // 一键纯净模式按钮
            Button(action: { withAnimation { isCleanMode = true; activePanel = .none } }) {
                Image(systemName: "eye.slash")
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            
            // 模式切换胶囊
            Button(action: { withAnimation(.spring(response: 0.25)) { showModeMenu.toggle() } }) {
                HStack(spacing: 5) {
                    Image(systemName: store.settings.studioMode.iconName)
                    Text(store.settings.studioMode.rawValue)
                        .font(.caption.weight(.black))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(AppTheme.accent, in: Capsule())
                .shadow(color: AppTheme.accent.opacity(0.45), radius: 8)
            }
        }
    }
    
    // MARK: - 右侧可收缩一级参数菜单（点亮即变色！）
    private var collapsibleSideDock: some View {
        HStack(spacing: 6) {
            // 侧边收缩/展开拉手按钮
            Button(action: {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    isSideDockExpanded.toggle()
                    if !isSideDockExpanded { activePanel = .none }
                }
            }) {
                Image(systemName: isSideDockExpanded ? "chevron.right" : "chevron.left")
                    .font(.system(size: 12, weight: .black))
                    .foregroundColor(isSideDockExpanded ? .white : .black)
                    .frame(width: 24, height: 48)
                    .background(
                        isSideDockExpanded ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(AppTheme.accent),
                        in: Capsule()
                    )
                    .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            }
            
            if isSideDockExpanded {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 10) {
                        // 1. 美颜（点亮变霓虹洋红）
                        sideToolButton(
                            icon: "sparkles",
                            label: "美颜",
                            isLit: store.settings.beauty.isEnabled || activePanel == .beauty,
                            litColor: AppTheme.neonPink
                        ) {
                            togglePanel(.beauty)
                        }
                        
                        // 2. 语音跟随 VoiceGlide（点亮变酸性绿）
                        sideToolButton(
                            icon: "waveform.and.person.filled",
                            label: "声控",
                            isLit: store.settings.scrollMode == .voice,
                            litColor: AppTheme.accent
                        ) {
                            store.settings.scrollMode = (store.settings.scrollMode == .voice) ? .fixedSpeed : .voice
                            engine.updateSpeedLive(settings: store.settings)
                        }
                        
                        // 3. 语速 / 模式调节
                        sideToolButton(
                            icon: "gauge.with.needle.fill",
                            label: "语速",
                            isLit: activePanel == .speed,
                            litColor: AppTheme.cyberCyan
                        ) {
                            togglePanel(.speed)
                        }
                        
                        // 4. 字号调节
                        sideToolButton(
                            icon: "textformat.size",
                            label: "字号",
                            isLit: activePanel == .font,
                            litColor: AppTheme.accent
                        ) {
                            togglePanel(.font)
                        }
                        
                        // 5. 颜色与背景透明度
                        sideToolButton(
                            icon: "paintpalette.fill",
                            label: "配色",
                            isLit: activePanel == .style,
                            litColor: AppTheme.cyberCyan
                        ) {
                            togglePanel(.style)
                        }
                        
                        // 6. 拍照提字 OCR
                        sideToolButton(
                            icon: "camera.viewfinder",
                            label: "提字",
                            isLit: showOCRScanner,
                            litColor: AppTheme.cyberCyan
                        ) {
                            showOCRScanner = true
                        }
                        
                        // 7. 九宫格构图辅助线
                        sideToolButton(
                            icon: "grid",
                            label: "构图",
                            isLit: store.settings.showCompositionGrid,
                            litColor: AppTheme.accent
                        ) {
                            store.settings.showCompositionGrid.toggle()
                        }
                        
                        // 8. 阅读引导线
                        sideToolButton(
                            icon: "line.3.horizontal.decrease",
                            label: "引导",
                            isLit: store.settings.showReadingGuide,
                            litColor: AppTheme.accent
                        ) {
                            store.settings.showReadingGuide.toggle()
                        }
                        
                        // 9. 文字镜像
                        sideToolButton(
                            icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            label: "镜像",
                            isLit: store.settings.mirrorText,
                            litColor: AppTheme.cyberCyan
                        ) {
                            store.settings.mirrorText.toggle()
                        }
                        
                        // 10. 翻转前后镜头
                        sideToolButton(
                            icon: "arrow.triangle.2.circlepath.camera.fill",
                            label: "翻转",
                            isLit: !engine.isFrontCamera,
                            litColor: AppTheme.accent
                        ) {
                            engine.flipCamera()
                            store.settings.isFrontCamera = engine.isFrontCamera
                        }
                        
                        // 11. 倒计时循环切换
                        sideToolButton(
                            icon: "timer",
                            label: store.settings.countdownSeconds == 0 ? "无倒" : "\(store.settings.countdownSeconds)秒",
                            isLit: store.settings.countdownSeconds > 0,
                            litColor: AppTheme.accent
                        ) {
                            let cycle = [0, 3, 5, 10]
                            if let idx = cycle.firstIndex(of: store.settings.countdownSeconds) {
                                store.settings.countdownSeconds = cycle[(idx + 1) % cycle.count]
                            } else {
                                store.settings.countdownSeconds = 3
                            }
                        }
                        
                        // 12. 横竖屏切换
                        sideToolButton(
                            icon: "rotate.right.fill",
                            label: "横竖",
                            isLit: store.settings.isOrientationLocked,
                            litColor: AppTheme.cyberCyan
                        ) {
                            toggleOrientation()
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                }
                .frame(width: 58)
                .frame(maxHeight: 410)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.15), lineWidth: 1))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
    
    /// 侧边一级按钮：点亮时背景发光变色，未点亮时暗黑半透明
    private func sideToolButton(icon: String, label: String, isLit: Bool, litColor: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                Text(label)
                    .font(.system(size: 9, weight: .heavy))
            }
            .foregroundColor(isLit ? .black : .white)
            .frame(width: 44, height: 44)
            .background(isLit ? litColor : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: isLit ? litColor.opacity(0.55) : .clear, radius: 6)
        }
    }
    
    private func togglePanel(_ panel: ActiveInlinePanel) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            activePanel = (activePanel == panel) ? .none : panel
        }
    }
    
    // MARK: - 一级内联参数调节抽屉（直接在主画面上方弹出，实时预览）
    @ViewBuilder
    private var inlineParameterDrawer: some View {
        VStack(spacing: 12) {
            HStack {
                Text(panelTitle)
                    .font(.subheadline.weight(.black))
                    .foregroundColor(AppTheme.accent)
                Spacer()
                Button(action: { withAnimation { activePanel = .none } }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            
            switch activePanel {
            case .beauty:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BeautyPreset.allCases.filter { $0 != .custom }) { preset in
                            let selected = (store.settings.beauty.preset == preset)
                            Button(action: { store.settings.beauty.applyPreset(preset) }) {
                                Text(preset.rawValue)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(selected ? AppTheme.neonPink : Color.white.opacity(0.12), in: Capsule())
                                    .foregroundColor(selected ? .white : .white.opacity(0.85))
                            }
                        }
                    }
                }
                VStack(spacing: 6) {
                    beautySlider("磨皮", $store.settings.beauty.smooth)
                    beautySlider("美白", $store.settings.beauty.whiten)
                    beautySlider("红润", $store.settings.beauty.rosy)
                    beautySlider("瘦脸", $store.settings.beauty.slimFace)
                    beautySlider("大眼", $store.settings.beauty.bigEyes)
                }
                
            case .font:
                HStack {
                    Text("字号 \(Int(store.settings.fontSize))pt").font(.caption.bold()).foregroundColor(.white).frame(width: 66, alignment: .leading)
                    Slider(value: $store.settings.fontSize, in: 16...54, step: 1).tint(AppTheme.accent)
                }
                
            case .speed:
                Picker("滚动模式", selection: $store.settings.scrollMode) {
                    ForEach(ScrollMode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .onChange(of: store.settings.scrollMode) { _ in engine.updateSpeedLive(settings: store.settings) }
                
                if store.settings.scrollMode == .fixedSpeed {
                    HStack {
                        Text("速度 \(Int(store.settings.fixedSpeed))").font(.caption.bold()).foregroundColor(.white).frame(width: 64, alignment: .leading)
                        Slider(value: $store.settings.fixedSpeed, in: 15...150, step: 5) { _ in engine.updateSpeedLive(settings: store.settings) }
                            .tint(AppTheme.cyberCyan)
                    }
                } else if store.settings.scrollMode == .wpm {
                    HStack {
                        Text("\(Int(store.settings.wordsPerMinute))字/分").font(.caption.bold()).foregroundColor(.white).frame(width: 64, alignment: .leading)
                        Slider(value: $store.settings.wordsPerMinute, in: 80...360, step: 10) { _ in engine.updateSpeedLive(settings: store.settings) }
                            .tint(AppTheme.cyberCyan)
                    }
                }
                
            case .style:
                HStack {
                    Text("字色").font(.caption.bold()).foregroundColor(.gray).frame(width: 36, alignment: .leading)
                    ForEach(ColorPreset.textPresets) { p in
                        Circle().fill(p.color).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(store.settings.textColorHex == p.hex ? AppTheme.accent : Color.gray, lineWidth: store.settings.textColorHex == p.hex ? 2.5 : 1))
                            .onTapGesture { store.settings.textColorHex = p.hex }
                    }
                    Spacer()
                }
                HStack {
                    Text("底色").font(.caption.bold()).foregroundColor(.gray).frame(width: 36, alignment: .leading)
                    ForEach(ColorPreset.bgPresets) { p in
                        Circle().fill(p.color).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(store.settings.bgColorHex == p.hex ? AppTheme.cyberCyan : Color.gray, lineWidth: store.settings.bgColorHex == p.hex ? 2.5 : 1))
                            .onTapGesture { store.settings.bgColorHex = p.hex }
                    }
                    Spacer()
                }
                HStack {
                    Text("透明 \(Int(store.settings.bgOpacity * 100))%").font(.caption.bold()).foregroundColor(.white).frame(width: 66, alignment: .leading)
                    Slider(value: $store.settings.bgOpacity, in: 0.0...1.0, step: 0.05).tint(AppTheme.cyberCyan)
                }
                
            case .none:
                EmptyView()
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.18), lineWidth: 1))
    }
    
    private var panelTitle: String {
        switch activePanel {
        case .beauty: return "✨ 实时美颜调节"
        case .font: return "🔠 字体大小调节"
        case .speed: return "⚡ 语速与滚动驱动"
        case .style: return "🎨 字体与背景配色"
        case .none: return ""
        }
    }
    
    private func beautySlider(_ name: String, _ binding: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.caption.bold()).foregroundColor(.white).frame(width: 32, alignment: .leading)
            Slider(value: Binding(
                get: { binding.wrappedValue },
                set: { binding.wrappedValue = $0; store.settings.beauty.preset = .custom }
            ), in: 0...1).tint(AppTheme.neonPink)
            Text("\(Int(binding.wrappedValue * 100))").font(.caption2.monospacedDigit()).foregroundColor(.gray).frame(width: 26, alignment: .trailing)
        }
    }
    
    // MARK: - 底部主控胶囊
    private func bottomControlDock(isLandscape: Bool) -> some View {
        VStack(spacing: 10) {
            // 实时麦克风音量条 + 状态
            HStack(spacing: 10) {
                Button(action: { engine.toggleScrolling(settings: store.settings) }) {
                    Image(systemName: engine.isScrolling ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .foregroundColor(engine.isScrolling ? .black : .white)
                        .frame(width: 40, height: 40)
                        .background(engine.isScrolling ? AppTheme.accent : Color.black.opacity(0.65), in: Circle())
                }
                
                VStack(spacing: 4) {
                    Text(engine.statusMessage == "就绪" ? "iPhone 麦克风收音" : engine.statusMessage)
                        .font(.caption2.bold())
                        .foregroundColor(.white)
                        .lineLimit(1)
                    GeometryReader { barGeo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.22))
                            Capsule()
                                .fill(AppTheme.micGreen)
                                .frame(width: max(8, barGeo.size.width * CGFloat(engine.micLevel)))
                                .animation(.linear(duration: 0.08), value: engine.micLevel)
                        }
                    }
                    .frame(height: 5)
                }
                .frame(maxWidth: .infinity)
                
                Button(action: { engine.resetProgress() }) {
                    Image(systemName: "backward.end.fill")
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.65), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            
            // 主操作栏：实时改稿 + 醒目渐变主按钮（录制/上线/录音/开始）
            HStack(spacing: 10) {
                Button(action: {
                    isEditing.toggle()
                    if !isEditing {
                        script.content = engine.scriptText
                        store.updateScript(script)
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: isEditing ? "checkmark" : "square.and.pencil")
                        Text(isEditing ? "保存" : "改稿").font(.caption.bold())
                    }
                    .foregroundColor(isEditing ? .black : .white)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(isEditing ? AppTheme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                
                Button(action: { engine.triggerPrimaryAction(settings: store.settings) }) {
                    Text(primaryActionTitle)
                        .font(.headline.weight(.black))
                        .foregroundColor(isPrimaryActive ? .white : .black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            isPrimaryActive
                                ? AnyShapeStyle(AppTheme.liveRed)
                                : AnyShapeStyle(AppTheme.heroGradient),
                            in: Capsule()
                        )
                        .shadow(color: (isPrimaryActive ? AppTheme.liveRed : AppTheme.accent).opacity(0.45), radius: 10)
                }
            }
            .padding(7)
            .background(Color.black.opacity(0.82), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
            .padding(.horizontal, 16)
        }
    }
    
    // MARK: - 提词文本区（含阅读聚焦引导线 & 双击暂停）
    @ViewBuilder
    private func prompterTextBox(height: CGFloat, bgOpacity: Double) -> some View {
        if isEditing {
            TextEditor(text: $engine.scriptText)
                .font(.system(size: 18))
                .scrollContentBackground(.hidden)
                .background(Color.black.opacity(0.85))
                .foregroundColor(.white)
                .cornerRadius(18)
                .frame(height: height)
        } else {
            ZStack {
                if store.settings.scrollMode == .voice {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .center, spacing: 14) {
                                ForEach(Array(engine.scriptLines.enumerated()), id: \.offset) { index, line in
                                    Text(line)
                                        .font(.system(size: store.settings.fontSize, weight: index == engine.currentLineIndex ? .heavy : .medium))
                                        .multilineTextAlignment(.center)
                                        .foregroundColor(
                                            index < engine.currentLineIndex
                                                ? Color.white.opacity(0.38)
                                                : (index == engine.currentLineIndex ? Color(hex: store.settings.highlightColorHex) : Color(hex: store.settings.textColorHex))
                                        )
                                        .frame(maxWidth: .infinity)
                                        .id(index)
                                        .onTapGesture { engine.currentLineIndex = index }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 28)
                        }
                        .onChange(of: engine.currentLineIndex) { newIdx in
                            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(newIdx, anchor: .center) }
                        }
                    }
                } else {
                    GeometryReader { inner in
                        Text(engine.scriptText)
                            .font(.system(size: store.settings.fontSize, weight: .bold))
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
                
                // 阅读聚焦引导线（点亮时显示）
                if store.settings.showReadingGuide {
                    HStack {
                        Image(systemName: "arrowtriangle.right.fill")
                            .font(.caption2)
                            .foregroundColor(AppTheme.accent)
                        Rectangle()
                            .fill(AppTheme.accent.opacity(0.35))
                            .frame(height: 1.5)
                        Image(systemName: "arrowtriangle.left.fill")
                            .font(.caption2)
                            .foregroundColor(AppTheme.accent)
                    }
                    .padding(.horizontal, 4)
                    .allowsHitTesting(false)
                }
            }
            .frame(height: height)
            .background(Color(hex: store.settings.bgColorHex).opacity(bgOpacity))
            .cornerRadius(18)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(bgOpacity > 0 ? 0.14 : 0), lineWidth: 1))
            .scaleEffect(x: store.settings.mirrorText ? -1 : 1, y: 1)
            .onTapGesture(count: 2) {
                engine.toggleScrolling(settings: store.settings)
            }
        }
    }
    
    private var modeDropdownMenu: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(StudioMode.allCases) { mode in
                let isSelected = (store.settings.studioMode == mode)
                Button(action: {
                    store.settings.studioMode = mode
                    withAnimation { showModeMenu = false }
                }) {
                    HStack(spacing: 12) {
                        Image(systemName: mode.iconName)
                            .frame(width: 24)
                            .foregroundColor(isSelected ? .black : AppTheme.accent)
                        Text(mode.rawValue)
                            .font(.body.bold())
                            .foregroundColor(isSelected ? .black : .white)
                        Spacer()
                        if isSelected { Image(systemName: "checkmark").font(.caption.bold()).foregroundColor(.black) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(isSelected ? AppTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .frame(width: 200)
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
    }
    
    private var isPrimaryActive: Bool {
        engine.isRecording || engine.isLiveStreaming || engine.liveState == .connecting
    }
    
    private var primaryActionTitle: String {
        switch store.settings.studioMode {
        case .live: return isPrimaryActive ? "结束直播" : "立即上线"
        case .video: return isPrimaryActive ? "停止录制" : "开始录制"
        case .audio: return isPrimaryActive ? "停止录音" : "开始录音"
        case .teleprompter: return engine.isScrolling ? "暂停滚动" : "开始提词"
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

// MARK: - 九宫格构图辅助线覆盖层
struct CompositionGridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                path.move(to: CGPoint(x: w / 3, y: 0)); path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: 2 * w / 3, y: 0)); path.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3)); path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: 2 * h / 3)); path.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }
            .stroke(Color.white.opacity(0.32), lineWidth: 0.8)
        }
    }
}
