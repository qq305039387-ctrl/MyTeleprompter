import SwiftUI
import UIKit

struct TeleprompterView: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var engine = TeleprompterEngine()
    
    @State var script: ScriptItem
    @State private var isEditing = false
    @State private var showSettings = false
    @State private var isLandscapeLocked = false
    
    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            
            ZStack {
                // 1. 底层背景：录像模式显示相机，纯提词模式显示纯色背景
                if store.settings.isCameraMode {
                    CameraPreview(session: engine.captureSession)
                        .ignoresSafeArea()
                } else {
                    Color(hex: store.settings.bgColorHex)
                        .ignoresSafeArea()
                }
                
                // 2. 主界面布局（自适应横竖屏）
                VStack(spacing: 0) {
                    // 顶部工具栏
                    topToolbar
                        .padding(.horizontal)
                        .padding(.top, isLandscape ? 8 : 12)
                    
                    // 提词内容区（纯提词模式占满屏幕，录像模式靠近镜头顶部）
                    prompterArea(isLandscape: isLandscape, totalHeight: geo.size.height)
                        .padding(.horizontal, isLandscape ? 40 : 12)
                        .padding(.top, 8)
                    
                    if store.settings.isCameraMode {
                        Spacer()
                    }
                    
                    // 底部控制栏
                    bottomControls(isLandscape: isLandscape)
                        .padding(.bottom, isLandscape ? 12 : 24)
                }
                
                // 3. 可视倒计时大字遮罩
                if engine.countdownValue > 0 {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        Text("\(engine.countdownValue)")
                            .font(.system(size: 120, weight: .bold, design: .rounded))
                            .foregroundColor(.yellow)
                            .shadow(radius: 10)
                    }
                    .transition(.opacity)
                }
            }
        }
        .onAppear {
            engine.scriptText = script.content
            if store.settings.isCameraMode {
                engine.startCamera(front: store.settings.isFrontCamera)
            }
        }
        .onDisappear {
            engine.stopAll()
            engine.stopCamera()
            // 自动保存修改后的脚本记录
            script.content = engine.scriptText
            store.updateScript(script)
            // 退出时恢复自由旋转
            AppDelegate.orientationLock = .allButUpsideDown
        }
        .onChange(of: store.settings.isCameraMode) { cameraOn in
            engine.stopAll()
            if cameraOn {
                engine.startCamera(front: store.settings.isFrontCamera)
            } else {
                engine.stopCamera()
            }
        }
        .sheet(isPresented: $showSettings) {
            PromptSettingsSheet()
                .environmentObject(store)
        }
    }
    
    // MARK: - 顶部工具栏
    private var topToolbar: some View {
        HStack(spacing: 12) {
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left.circle.fill")
                    .font(.title2)
                    .foregroundColor(.white)
            }
            
            // 模式切换：录像 vs 纯提词
            Picker("模式", selection: $store.settings.isCameraMode) {
                Text("录像").tag(true)
                Text("纯提词").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(width: 130)
            .background(Color.black.opacity(0.4))
            .cornerRadius(8)
            
            Spacer()
            
            // 前后摄像头反转（仅录像模式显示）
            if store.settings.isCameraMode {
                Button(action: {
                    engine.flipCamera()
                    store.settings.isFrontCamera = engine.isFrontCamera
                }) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.title3)
                        .padding(8)
                        .background(Color.black.opacity(0.5))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                }
            }
            
            // 横竖屏一键切换
            Button(action: toggleOrientation) {
                Image(systemName: "rotate.right.fill")
                    .font(.title3)
                    .padding(8)
                    .background(Color.black.opacity(0.5))
                    .foregroundColor(.white)
                    .clipShape(Circle())
            }
            
            // 样式与速度设置
            Button(action: { showSettings = true }) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
                    .padding(8)
                    .background(Color.black.opacity(0.5))
                    .foregroundColor(.white)
                    .clipShape(Circle())
            }
        }
    }
    
    // MARK: - 提词显示与实时编辑区
    @ViewBuilder
    private func prompterArea(isLandscape: Bool, totalHeight: CGFloat) -> some View {
        let boxHeight: CGFloat = store.settings.isCameraMode
            ? (isLandscape ? totalHeight * 0.45 : totalHeight * 0.34)
            : (totalHeight * 0.72)
        
        let bgColor = store.settings.isCameraMode
            ? Color(hex: store.settings.bgColorHex).opacity(store.settings.bgOpacity)
            : Color.clear
        
        if isEditing {
            TextEditor(text: $engine.scriptText)
                .font(.system(size: 18))
                .scrollContentBackground(.hidden)
                .background(Color.black.opacity(0.8))
                .foregroundColor(.white)
                .cornerRadius(12)
                .frame(height: boxHeight)
        } else {
            ZStack {
                if store.settings.scrollMode == .voice {
                    // 声音跟随模式（按行高亮滚动）
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(engine.scriptLines.enumerated()), id: \.offset) { index, line in
                                    Text(line)
                                        .font(.system(size: store.settings.fontSize, weight: index == engine.currentLineIndex ? .bold : .regular))
                                        .foregroundColor(index == engine.currentLineIndex ? Color(hex: store.settings.highlightColorHex) : Color(hex: store.settings.textColorHex).opacity(0.75))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(index)
                                        .onTapGesture {
                                            engine.currentLineIndex = index
                                        }
                                }
                            }
                            .padding()
                        }
                        .onChange(of: engine.currentLineIndex) { newIndex in
                            withAnimation(.easeInOut(duration: 0.3)) {
                                proxy.scrollTo(newIndex, anchor: .center)
                            }
                        }
                    }
                } else {
                    // 固定速度 / WPM 平滑像素滚动模式（支持手势微调）
                    GeometryReader { innerGeo in
                        Text(engine.scriptText)
                            .font(.system(size: store.settings.fontSize, weight: .medium))
                            .foregroundColor(Color(hex: store.settings.textColorHex))
                            .lineSpacing(10)
                            .frame(width: innerGeo.size.width - 24, alignment: .leading)
                            .padding(12)
                            .offset(y: (innerGeo.size.height * 0.35) - engine.scrollOffset)
                    }
                    .clipped()
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                engine.scrollOffset = max(0, engine.scrollOffset - value.translation.height * 0.15)
                            }
                    )
                }
            }
            .frame(height: boxHeight)
            .background(bgColor)
            .cornerRadius(12)
        }
    }
    
    // MARK: - 底部控制栏
    private func bottomControls(isLandscape: Bool) -> some View {
        VStack(spacing: isLandscape ? 8 : 14) {
            // 状态与当前模式标签
            HStack {
                Text(engine.statusMessage)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.5))
                    .foregroundColor(.white)
                    .cornerRadius(8)
                
                Text(modeBadgeText)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.75))
                    .foregroundColor(.white)
                    .cornerRadius(8)
            }
            
            HStack(spacing: 42) {
                // 实时改稿
                Button(action: {
                    isEditing.toggle()
                    if !isEditing {
                        script.content = engine.scriptText
                        store.updateScript(script)
                    }
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: isEditing ? "checkmark.circle.fill" : "pencil.circle.fill")
                            .font(.system(size: 30))
                        Text(isEditing ? "保存" : "改稿").font(.caption2)
                    }
                    .foregroundColor(.white)
                }
                
                // 主控按钮（录像模式为红点，纯提词模式为播放/暂停）
                Button(action: { engine.toggleStartStop(settings: store.settings) }) {
                    if store.settings.isCameraMode {
                        ZStack {
                            Circle()
                                .stroke(Color.white, lineWidth: 4)
                                .frame(width: 68, height: 68)
                            Circle()
                                .fill(engine.isRecording ? Color.red : Color.white)
                                .frame(width: engine.isRecording ? 30 : 54, height: engine.isRecording ? 30 : 54)
                                .cornerRadius(engine.isRecording ? 8 : 27)
                        }
                    } else {
                        Image(systemName: engine.isRunning ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                            .foregroundColor(.yellow)
                    }
                }
                
                // 重置回开头
                Button(action: { engine.resetProgress() }) {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .font(.system(size: 30))
                        Text("重头").font(.caption2)
                    }
                    .foregroundColor(.white)
                }
            }
        }
    }
    
    private var modeBadgeText: String {
        switch store.settings.scrollMode {
        case .voice: return "声音跟随"
        case .fixedSpeed: return "固定速度 \(Int(store.settings.fixedSpeed))"
        case .wpm: return "\(Int(store.settings.wordsPerMinute)) 字/分"
        }
    }
    
    // MARK: - 编程切换横竖屏（iOS 16+）
    private func toggleOrientation() {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let currentlyLandscape = windowScene.interfaceOrientation.isLandscape
        let targetMask: UIInterfaceOrientationMask = currentlyLandscape ? .portrait : .landscapeRight
        AppDelegate.orientationLock = targetMask
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: targetMask)) { _ in }
        // 短暂延迟后恢复允许重力感应自适应
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            AppDelegate.orientationLock = .allButUpsideDown
        }
    }
}

// MARK: - 样式、颜色、速度、倒计时设置面板
struct PromptSettingsSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        NavigationStack {
            Form {
                Section("滚动模式") {
                    Picker("驱动方式", selection: $store.settings.scrollMode) {
                        ForEach(ScrollMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    
                    if store.settings.scrollMode == .fixedSpeed {
                        VStack(alignment: .leading) {
                            Text("固定滚动速度: \(Int(store.settings.fixedSpeed))")
                            Slider(value: $store.settings.fixedSpeed, in: 15...150, step: 5)
                        }
                    } else if store.settings.scrollMode == .wpm {
                        VStack(alignment: .leading) {
                            Text("每分钟字数 (WPM): \(Int(store.settings.wordsPerMinute)) 字/分")
                            Slider(value: $store.settings.wordsPerMinute, in: 80...360, step: 10)
                        }
                    } else {
                        Text("离线语音识别会实时跟随你的口播进度自动滚动。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                
                Section("可视倒计时") {
                    Picker("开始前倒计时", selection: $store.settings.countdownSeconds) {
                        Text("无").tag(0)
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                        Text("10 秒").tag(10)
                    }
                    .pickerStyle(.segmented)
                }
                
                Section("字体与颜色") {
                    VStack(alignment: .leading) {
                        Text("字体大小: \(Int(store.settings.fontSize)) pt")
                        Slider(value: $store.settings.fontSize, in: 16...48, step: 1)
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("字体颜色")
                        HStack(spacing: 14) {
                            ForEach(ColorPreset.textPresets) { preset in
                                Circle()
                                    .fill(preset.color)
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().stroke(Color.gray, lineWidth: 1))
                                    .overlay(
                                        store.settings.textColorHex == preset.hex
                                            ? Image(systemName: "checkmark").font(.caption).foregroundColor(preset.hex == "#FFFFFF" ? .black : .white)
                                            : nil
                                    )
                                    .onTapGesture { store.settings.textColorHex = preset.hex }
                            }
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("背景颜色")
                        HStack(spacing: 14) {
                            ForEach(ColorPreset.bgPresets) { preset in
                                Circle()
                                    .fill(preset.color)
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().stroke(Color.gray, lineWidth: 1))
                                    .overlay(
                                        store.settings.bgColorHex == preset.hex
                                            ? Image(systemName: "checkmark").font(.caption).foregroundColor(preset.hex == "#FFFFFF" ? .black : .white)
                                            : nil
                                    )
                                    .onTapGesture { store.settings.bgColorHex = preset.hex }
                            }
                        }
                    }
                    
                    VStack(alignment: .leading) {
                        Text("提词框背景透明度: \(Int(store.settings.bgOpacity * 100))%")
                        Slider(value: $store.settings.bgOpacity, in: 0.1...1.0, step: 0.05)
                    }
                }
            }
            .navigationTitle("提词器设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
