import SwiftUI
import UIKit

enum ActiveInlinePanel: Equatable {
    case none, prompter, tools
}

struct TeleprompterView: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var engine = TeleprompterEngine()
    
    @State var script: ScriptItem
    @State private var isEditing = false
    @State private var showLiveConfig = false
    @State private var showOCRScanner = false
    
    @State private var isSideDockExpanded: Bool = true
    @State private var activePanel: ActiveInlinePanel = .none
    @State private var isCleanMode: Bool = false
    @State private var prompterTab: Int = 0
    
    @State private var boxOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var boxHeight: CGFloat = 215
    @State private var resizeStartHeight: CGFloat = 215
    
    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isCameraVisible = (store.settings.studioMode == .video || store.settings.studioMode == .live)
            
            ZStack {
                // 1. 100% 苹果原生相机预览（支持后置双指捏合变焦）
                if isCameraVisible {
                    CameraPreview(session: engine.captureSession) { scale, isBegan in
                        engine.handlePinchZoom(scale: scale, isBegan: isBegan)
                    }
                    .ignoresSafeArea()
                } else {
                    Color(hex: store.settings.bgColorHex).ignoresSafeArea()
                }
                
                // 2. 九宫格构图辅助线
                if isCameraVisible && store.settings.showCompositionGrid {
                    CompositionGridOverlay().ignoresSafeArea().allowsHitTesting(false)
                }
                
                // 3. 前置镜头眼神焦点提示点
                if isCameraVisible && engine.isFrontCamera && store.settings.showEyeContactDot && !isLandscape {
                    VStack {
                        Circle().fill(AppTheme.accent).frame(width: 6, height: 6).padding(.top, 4)
                        Spacer()
                    }.allowsHitTesting(false)
                }
                
                // 4. 主工作台层
                VStack(spacing: 0) {
                    if !isCleanMode {
                        topNavigationBar.padding(.horizontal, 14).padding(.top, 10)
                    } else {
                        HStack {
                            Spacer()
                            Button("退出纯净") { withAnimation { isCleanMode = false } }
                                .font(.caption.weight(.semibold)).foregroundColor(.black)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.white.opacity(0.9), in: Capsule())
                        }.padding(.horizontal, 16).padding(.top, 10)
                    }
                    
                    prompterContainer(geo: geo)
                        .padding(.horizontal, 12)
                        .padding(.trailing, (isSideDockExpanded && !isCleanMode && store.settings.studioMode != .teleprompter) ? 54 : 0)
                        .padding(.top, 10)
                        .offset(boxOffset)
                    
                    Spacer()
                    
                    // 后置摄像头变焦快捷档位条（仅后置镜头时出现，支持 0.5x / 1x / 2x / 3x / 5x）
                    if isCameraVisible && !engine.isFrontCamera && !isCleanMode && activePanel == .none {
                        rearCameraZoomBar
                            .padding(.bottom, 10)
                            .transition(.opacity)
                    }
                    
                    if activePanel != .none && !isCleanMode {
                        inlineDrawer
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    
                    if !isCleanMode {
                        unifiedBottomBar
                            .padding(.horizontal, 14)
                            .padding(.bottom, isLandscape ? 8 : 16)
                    }
                }
                
                // 5. 右侧极简可收缩菜单（仅保留 提词 / 工具 / 提字 3 键）
                if !isCleanMode {
                    HStack { Spacer(); streamlinedSideDock.padding(.trailing, 8) }
                }
                
                // 6. 可视倒计时
                if engine.countdownValue > 0 {
                    ZStack {
                        Color.black.opacity(0.55).ignoresSafeArea()
                        Text("\(engine.countdownValue)")
                            .font(.system(size: 120, weight: .bold, design: .rounded))
                            .foregroundColor(AppTheme.accent)
                    }
                }
            }
        }
        .onAppear {
            engine.scriptText = script.content
            engine.startCameraForMode(settings: store.settings)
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
            engine.startCameraForMode(settings: store.settings)
        }
        .onChange(of: store.settings.videoQuality) { _ in
            if store.settings.studioMode == .video {
                engine.startCameraForMode(settings: store.settings)
            }
        }
        .sheet(isPresented: $showLiveConfig) {
            LivePlatformConfigSheet(platform: store.settings.selectedLivePlatform).environmentObject(store)
        }
        .sheet(isPresented: $showOCRScanner) {
            OCRScannerView { extracted in
                engine.scriptText = extracted; engine.resetProgress()
                script.content = extracted; store.updateScript(script)
                engine.statusMessage = "已导入提字内容"
            }
        }
    }
    
    // MARK: - 后置摄像头变焦条（0.5x / 1x / 2x / 3x / 5x）
    private var rearCameraZoomBar: some View {
        HStack(spacing: 8) {
            ForEach(engine.availableZoomPresets, id: \.self) { preset in
                let isSelected = abs(engine.displayZoomFactor - preset) < 0.18
                Button(action: { engine.setZoom(displayFactor: preset, animated: true) }) {
                    Text(formatZoomLabel(preset, isSelected: isSelected))
                        .font(.system(size: 12, weight: isSelected ? .bold : .medium, design: .rounded))
                        .foregroundColor(isSelected ? .black : .white)
                        .frame(minWidth: 36, minHeight: 32)
                        .padding(.horizontal, 6)
                        .background(isSelected ? AppTheme.accent : Color.black.opacity(0.55), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(isSelected ? 0 : 0.16), lineWidth: 0.8))
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }
    
    private func formatZoomLabel(_ preset: CGFloat, isSelected: Bool) -> String {
        let val = isSelected ? engine.displayZoomFactor : preset
        if val < 0.95 {
            return String(format: "%.1fx", val)
        } else if abs(val.rounded() - val) < 0.08 {
            return "\(Int(val.rounded()))x"
        } else {
            return String(format: "%.1fx", val)
        }
    }
    
    // MARK: - 顶部导航栏
    private var topNavigationBar: some View {
        HStack(spacing: 8) {
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left").font(.subheadline.weight(.semibold))
                    .foregroundColor(.white).frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            Spacer()
            HStack(spacing: 2) {
                ForEach(StudioMode.allCases) { mode in
                    let active = (store.settings.studioMode == mode)
                    Button(action: { withAnimation(.easeInOut(duration: 0.2)) { store.settings.studioMode = mode } }) {
                        Text(mode.rawValue).font(.caption.weight(active ? .semibold : .regular)).lineLimit(1).fixedSize()
                            .foregroundColor(active ? .black : .white.opacity(0.75))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(active ? Color.white : Color.clear, in: Capsule())
                    }
                }
            }
            .padding(3).background(.ultraThinMaterial, in: Capsule())
            Spacer()
            if store.settings.studioMode == .video || store.settings.studioMode == .live {
                Button(action: { engine.flipCamera(); store.settings.isFrontCamera = engine.isFrontCamera }) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.subheadline)
                        .foregroundColor(.white).frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                }
            } else {
                Button(action: { withAnimation { isCleanMode = true; activePanel = .none } }) {
                    Image(systemName: "eye.slash").font(.subheadline)
                        .foregroundColor(.white).frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                }
            }
        }
    }
    
    // MARK: - 悬浮提词框
    private func prompterContainer(geo: GeometryProxy) -> some View {
        let isPure = (store.settings.studioMode == .teleprompter)
        let targetHeight = isPure ? (geo.size.height - 200) : boxHeight
        let bgOp = isPure ? 0.0 : store.settings.bgOpacity
        
        return VStack(spacing: 0) {
            if !isPure && !isCleanMode {
                Capsule().fill(Color.white.opacity(0.32)).frame(width: 36, height: 4)
                    .padding(.top, 6).padding(.bottom, 2).contentShape(Rectangle())
                    .gesture(DragGesture()
                        .onChanged { val in boxOffset = CGSize(width: dragStartOffset.width + val.translation.width, height: dragStartOffset.height + val.translation.height) }
                        .onEnded { _ in dragStartOffset = boxOffset })
            }
            if isEditing {
                TextEditor(text: $engine.scriptText).font(.system(size: 17)).scrollContentBackground(.hidden)
                    .foregroundColor(.white).padding(.horizontal, 10).frame(height: targetHeight)
            } else {
                ZStack {
                    if store.settings.scrollMode == .voice {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .center, spacing: 14) {
                                    ForEach(Array(engine.scriptLines.enumerated()), id: \.offset) { idx, line in
                                        Text(line)
                                            .font(.system(size: store.settings.fontSize, weight: idx == engine.currentLineIndex ? .bold : .regular))
                                            .multilineTextAlignment(.center)
                                            .foregroundColor(idx < engine.currentLineIndex ? Color.white.opacity(0.35) : (idx == engine.currentLineIndex ? Color(hex: store.settings.highlightColorHex) : Color(hex: store.settings.textColorHex)))
                                            .frame(maxWidth: .infinity).id(idx)
                                            .onTapGesture { engine.currentLineIndex = idx }
                                    }
                                }.padding(.horizontal, 14).padding(.vertical, 24)
                            }
                            .onChange(of: engine.currentLineIndex) { newIdx in
                                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(newIdx, anchor: .center) }
                            }
                        }
                    } else {
                        GeometryReader { inner in
                            Text(engine.scriptText).font(.system(size: store.settings.fontSize, weight: .medium))
                                .multilineTextAlignment(.center).foregroundColor(Color(hex: store.settings.textColorHex))
                                .lineSpacing(10).frame(width: inner.size.width - 24).padding(12)
                                .offset(y: (inner.size.height * 0.3) - engine.scrollOffset)
                        }.clipped()
                        .gesture(DragGesture().onChanged { val in engine.scrollOffset = max(0, engine.scrollOffset - val.translation.height * 0.18) })
                    }
                    if store.settings.showReadingGuide {
                        Rectangle().fill(AppTheme.accent.opacity(0.28)).frame(height: 1).padding(.horizontal, 12).allowsHitTesting(false)
                    }
                }
                .frame(height: targetHeight)
                .scaleEffect(x: store.settings.mirrorText ? -1 : 1, y: 1)
                .onTapGesture(count: 2) { engine.toggleScrolling(settings: store.settings) }
            }
            if !isPure && !isCleanMode {
                HStack { Spacer(); Image(systemName: "equal").font(.system(size: 10)).foregroundColor(.white.opacity(0.35)); Spacer() }
                    .padding(.vertical, 4).contentShape(Rectangle())
                    .gesture(DragGesture()
                        .onChanged { val in boxHeight = min(geo.size.height * 0.62, max(120, resizeStartHeight + val.translation.height)) }
                        .onEnded { _ in resizeStartHeight = boxHeight })
            }
        }
        .background(Color(hex: store.settings.bgColorHex).opacity(bgOp)).cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(bgOp > 0 ? 0.12 : 0), lineWidth: 0.8))
    }
    
    // MARK: - 右侧极简 3 键一级菜单（提词 / 提字 / 工具）
    private var streamlinedSideDock: some View {
        HStack(spacing: 5) {
            Button(action: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    isSideDockExpanded.toggle()
                    if !isSideDockExpanded { activePanel = .none }
                }
            }) {
                Image(systemName: isSideDockExpanded ? "chevron.right" : "chevron.left")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(isSideDockExpanded ? .white.opacity(0.8) : .black)
                    .frame(width: 20, height: 42)
                    .background(isSideDockExpanded ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(AppTheme.accent), in: Capsule())
            }
            if isSideDockExpanded {
                VStack(spacing: 8) {
                    dockButton(icon: "textformat.size", title: "提词", isLit: activePanel == .prompter || store.settings.scrollMode == .voice) { togglePanel(.prompter) }
                    dockButton(icon: "camera.viewfinder", title: "提字", isLit: showOCRScanner) { activePanel = .none; showOCRScanner = true }
                    dockButton(icon: "square.grid.2x2", title: "工具", isLit: activePanel == .tools || store.settings.showCompositionGrid) { togglePanel(.tools) }
                }
                .padding(.vertical, 8).padding(.horizontal, 5)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppTheme.border, lineWidth: 0.8))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
    
    private func dockButton(icon: String, title: String, isLit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.system(size: 9, weight: .semibold))
            }
            .foregroundColor(isLit ? .black : .white.opacity(0.9))
            .frame(width: 42, height: 42)
            .background(isLit ? AppTheme.accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }
    
    private func togglePanel(_ panel: ActiveInlinePanel) {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) { activePanel = (activePanel == panel) ? .none : panel }
    }
    
    // MARK: - 一级内联调节面板
    @ViewBuilder
    private var inlineDrawer: some View {
        VStack(spacing: 10) {
            HStack {
                Text(activePanel == .prompter ? "提词与滚动参数" : "拍摄辅助工具")
                    .font(.subheadline.weight(.semibold)).foregroundColor(.white)
                Spacer()
                Button(action: { withAnimation { activePanel = .none } }) {
                    Image(systemName: "xmark.circle.fill").font(.body).foregroundColor(.white.opacity(0.55))
                }
            }
            switch activePanel {
            case .prompter:
                Picker("分类", selection: $prompterTab) { Text("滚动与语速").tag(0); Text("字号与配色").tag(1) }.pickerStyle(.segmented)
                if prompterTab == 0 {
                    Picker("驱动", selection: $store.settings.scrollMode) { ForEach(ScrollMode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                        .onChange(of: store.settings.scrollMode) { _ in engine.updateSpeedLive(settings: store.settings) }
                    if store.settings.scrollMode == .fixedSpeed {
                        sliderRow("速度", $store.settings.fixedSpeed, range: 15...150, scale: 1, suffix: "")
                            .onChange(of: store.settings.fixedSpeed) { _ in engine.updateSpeedLive(settings: store.settings) }
                    } else if store.settings.scrollMode == .wpm {
                        sliderRow("语速", $store.settings.wordsPerMinute, range: 80...360, scale: 1, suffix: "字")
                            .onChange(of: store.settings.wordsPerMinute) { _ in engine.updateSpeedLive(settings: store.settings) }
                    } else {
                        Text("已启用逐行语音跟随（连续字词 + 中文拼音容错）").font(.caption2).foregroundColor(AppTheme.textSecondary)
                    }
                } else {
                    sliderRow("字号", $store.settings.fontSize, range: 16...50, scale: 1, suffix: "pt")
                    sliderRow("底透", $store.settings.bgOpacity, range: 0...1, scale: 100, suffix: "%")
                    HStack(spacing: 12) {
                        Text("字色").font(.caption).foregroundColor(AppTheme.textSecondary)
                        ForEach(ColorPreset.textPresets) { p in
                            Circle().fill(p.color).frame(width: 22, height: 22)
                                .overlay(Circle().stroke(store.settings.textColorHex == p.hex ? AppTheme.accent : Color.gray, lineWidth: store.settings.textColorHex == p.hex ? 2.5 : 0.8))
                                .onTapGesture { store.settings.textColorHex = p.hex }
                        }
                        Spacer()
                    }
                }
            case .tools:
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    toolChip("构图网格", icon: "grid", lit: store.settings.showCompositionGrid) { store.settings.showCompositionGrid.toggle() }
                    toolChip("引导线", icon: "minus", lit: store.settings.showReadingGuide) { store.settings.showReadingGuide.toggle() }
                    toolChip("文字镜像", icon: "arrow.left.and.right", lit: store.settings.mirrorText) { store.settings.mirrorText.toggle() }
                    toolChip(store.settings.countdownSeconds == 0 ? "无倒计时" : "倒计 \(store.settings.countdownSeconds)s", icon: "timer", lit: store.settings.countdownSeconds > 0) {
                        let cycle = [0, 3, 5, 10]
                        store.settings.countdownSeconds = cycle[((cycle.firstIndex(of: store.settings.countdownSeconds) ?? 0) + 1) % cycle.count]
                    }
                    toolChip("横竖切换", icon: "rotate.right", lit: false) { toggleOrientation() }
                    toolChip("纯净画面", icon: "eye.slash", lit: false) { withAnimation { isCleanMode = true; activePanel = .none } }
                    if store.settings.studioMode == .live {
                        toolChip("\(store.settings.selectedLivePlatform.rawValue)设置", icon: "antenna.radiowaves.left.and.right", lit: true) { activePanel = .none; showLiveConfig = true }
                    }
                }
            case .none: EmptyView()
            }
        }
        .padding(14).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppTheme.border, lineWidth: 0.8))
    }
    
    // MARK: - 底部控制栏
    private var unifiedBottomBar: some View {
        VStack(spacing: 6) {
            if engine.isLiveStreaming {
                Text("\(store.settings.selectedLivePlatform.rawValue) 直播中 · \(formatElapsed(engine.liveElapsedSeconds)) · \(Int(engine.liveBitrateKbps)) kbps")
                    .font(.caption2.monospacedDigit()).foregroundColor(.white)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(AppTheme.liveRed.opacity(0.85), in: Capsule())
            } else if engine.statusMessage != "就绪" {
                Text(engine.statusMessage)
                    .font(.caption2).foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Color.black.opacity(0.55), in: Capsule())
            }
            
            VStack(spacing: 0) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule().fill(AppTheme.micGreen)
                            .frame(width: max(4, g.size.width * CGFloat(engine.micLevel)))
                            .animation(.linear(duration: 0.08), value: engine.micLevel)
                    }
                }
                .frame(height: 2.5).padding(.horizontal, 22).padding(.top, 5)
                
                HStack(spacing: 10) {
                    Button(action: { engine.toggleScrolling(settings: store.settings) }) {
                        Image(systemName: engine.isScrolling ? "pause.fill" : "play.fill")
                            .font(.subheadline).foregroundColor(engine.isScrolling ? .black : .white)
                            .frame(width: 40, height: 40)
                            .background(engine.isScrolling ? AppTheme.accent : Color.white.opacity(0.10), in: Circle())
                    }
                    
                    Button(action: {
                        isEditing.toggle()
                        if !isEditing { script.content = engine.scriptText; store.updateScript(script) }
                    }) {
                        Image(systemName: isEditing ? "checkmark" : "square.and.pencil")
                            .font(.subheadline).foregroundColor(isEditing ? .black : .white)
                            .frame(width: 40, height: 40)
                            .background(isEditing ? Color.white : Color.white.opacity(0.10), in: Circle())
                    }
                    
                    Button(action: { engine.triggerPrimaryAction(settings: store.settings) }) {
                        Text(primaryActionTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(isPrimaryActive ? .white : .black)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(isPrimaryActive ? AppTheme.liveRed : AppTheme.accent, in: Capsule())
                    }
                    
                    Button(action: { engine.resetProgress() }) {
                        Image(systemName: "backward.end.fill").font(.subheadline).foregroundColor(.white)
                            .frame(width: 40, height: 40).background(Color.white.opacity(0.10), in: Circle())
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).stroke(AppTheme.border, lineWidth: 0.8))
        }
    }
    
    private func toolChip(_ title: String, icon: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) { Image(systemName: icon).font(.caption); Text(title).font(.caption2.weight(.medium)).lineLimit(1) }
                .foregroundColor(lit ? .black : .white).frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(lit ? AppTheme.accent : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
        }
    }
    private func sliderRow(_ name: String, _ binding: Binding<Double>, range: ClosedRange<Double>, scale: Double, suffix: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.caption).foregroundColor(.white.opacity(0.85)).frame(width: 34, alignment: .leading)
            Slider(value: binding, in: range).tint(AppTheme.accent)
            Text("\(Int(binding.wrappedValue * scale))\(suffix)").font(.caption2.monospacedDigit()).foregroundColor(AppTheme.textSecondary).frame(width: 38, alignment: .trailing)
        }
    }
    private var isPrimaryActive: Bool { engine.isRecording || engine.isLiveStreaming || engine.liveState == .connecting }
    private var primaryActionTitle: String {
        switch store.settings.studioMode {
        case .live: return isPrimaryActive ? "结束直播" : "上线"
        case .video: return isPrimaryActive ? "停止" : "录制"
        case .audio: return isPrimaryActive ? "停止" : "录音"
        case .teleprompter: return engine.isScrolling ? "暂停" : "开始"
        }
    }
    private func formatElapsed(_ sec: Int) -> String { String(format: "%02d:%02d", sec / 60, sec % 60) }
    private func toggleOrientation() {
        guard let ws = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let mask: UIInterfaceOrientationMask = ws.interfaceOrientation.isLandscape ? .portrait : .landscapeRight
        AppDelegate.orientationLock = mask
        ws.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        if !store.settings.isOrientationLocked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { AppDelegate.orientationLock = .allButUpsideDown }
        }
    }
}

struct CompositionGridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width; let h = geo.size.height
            Path { p in
                p.move(to: CGPoint(x: w / 3, y: 0)); p.addLine(to: CGPoint(x: w / 3, y: h))
                p.move(to: CGPoint(x: 2 * w / 3, y: 0)); p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                p.move(to: CGPoint(x: 0, y: h / 3)); p.addLine(to: CGPoint(x: w, y: h / 3))
                p.move(to: CGPoint(x: 0, y: 2 * h / 3)); p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }.stroke(Color.white.opacity(0.28), lineWidth: 0.7)
        }
    }
}
