import SwiftUI

struct HubCenterView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var editingPlatform: LivePlatform? = nil
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LIVE HUB")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .foregroundColor(AppTheme.cyberCyan)
                            .tracking(3)
                        Text("直播与创作中心")
                            .font(.system(size: 32, weight: .black))
                            .foregroundColor(.white)
                    }
                    
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(StudioMode.allCases) { mode in
                            let isCurrent = (store.settings.studioMode == mode)
                            Button(action: {
                                store.settings.studioMode = mode
                                if let first = store.scripts.first { store.activeScriptForStudio = first }
                            }) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Image(systemName: mode.iconName)
                                        .font(.title2.bold())
                                        .foregroundColor(isCurrent ? .black : AppTheme.accent)
                                        .frame(width: 44, height: 44)
                                        .background(isCurrent ? AppTheme.accent : AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                                    Text(mode.rawValue)
                                        .font(.headline.bold())
                                        .foregroundColor(.white)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 20))
                                .overlay(RoundedRectangle(cornerRadius: 20).stroke(isCurrent ? AppTheme.accent : AppTheme.border, lineWidth: isCurrent ? 1.5 : 1))
                            }
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 12) {
                        Text("多平台 RTMP 直连")
                            .font(.headline.bold())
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
                                    Text(platform.rawValue).font(.headline.bold()).foregroundColor(.white)
                                    Text(configured ? "已配置推流码 · 随时开播" : "未配置推流码")
                                        .font(.caption)
                                        .foregroundColor(configured ? AppTheme.micGreen : .gray)
                                }
                                Spacer()
                                Button(action: { editingPlatform = platform }) {
                                    Text("配置").font(.caption.bold())
                                        .padding(.horizontal, 12).padding(.vertical, 7)
                                        .background(AppTheme.elevatedBg, in: Capsule()).foregroundColor(.white)
                                }
                                Button(action: {
                                    store.settings.selectedLivePlatform = platform
                                    store.settings.studioMode = .live
                                    if let first = store.scripts.first { store.activeScriptForStudio = first }
                                }) {
                                    Text("开播").font(.caption.bold())
                                        .padding(.horizontal, 14).padding(.vertical, 7)
                                        .background(AppTheme.accent, in: Capsule()).foregroundColor(.black)
                                }
                            }
                            .padding(14)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
                        }
                    }
                    Spacer(minLength: 96)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .sheet(item: $editingPlatform) { p in
                LivePlatformConfigSheet(platform: p).environmentObject(store)
            }
        }
    }
}

struct LivePlatformConfigSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    let platform: LivePlatform
    @State private var serverURL: String = ""
    @State private var streamKey: String = ""
    
    var body: some View {
        NavigationStack {
            Form {
                Section("平台获取指引") {
                    Text(platform.guideHint).font(.footnote).foregroundColor(.secondary)
                }
                Section("RTMP 推流参数") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("服务器地址 (Server URL)").font(.caption).foregroundColor(.gray)
                        TextField("rtmp://...", text: $serverURL).autocapitalization(.none).disableAutocorrection(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("推流码 / 串流密钥 (Stream Key)").font(.caption).foregroundColor(.gray)
                        TextField("粘贴推流密钥", text: $streamKey).autocapitalization(.none).disableAutocorrection(true)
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
                serverURL = cfg.serverURL; streamKey = cfg.streamKey
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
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

struct VisualTimerView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var targetSeconds: Int = 60
    @State private var remainingSeconds: Int = 60
    @State private var isRunning = false
    @State private var timer: Timer? = nil
    
    var progress: Double { targetSeconds > 0 ? Double(remainingSeconds) / Double(targetSeconds) : 0 }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 26) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("VISUAL TIMER")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .foregroundColor(AppTheme.accent).tracking(3)
                        Text("可视计时器")
                            .font(.system(size: 32, weight: .black)).foregroundColor(.white)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.top, 12)
                
                ZStack {
                    Circle().stroke(Color.white.opacity(0.08), lineWidth: 16)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(remainingSeconds <= 10 ? AppTheme.liveRed : AppTheme.accent, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: (remainingSeconds <= 10 ? AppTheme.liveRed : AppTheme.accent).opacity(0.4), radius: 10)
                        .animation(.linear(duration: 0.25), value: progress)
                    
                    VStack(spacing: 6) {
                        Text(String(format: "%02d:%02d", remainingSeconds / 60, remainingSeconds % 60))
                            .font(.system(size: 54, weight: .black, design: .monospaced))
                            .foregroundColor(.white)
                        Text(isRunning ? "计时中" : "准备就绪").font(.caption).foregroundColor(.gray)
                    }
                }
                .frame(width: 220, height: 220)
                
                HStack(spacing: 10) {
                    ForEach([30, 60, 120, 180, 300], id: \.self) { sec in
                        Button(action: {
                            stopTimer(); targetSeconds = sec; remainingSeconds = sec
                        }) {
                            Text(sec >= 60 ? "\(sec / 60)分" : "\(sec)秒")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(targetSeconds == sec ? AppTheme.accent : AppTheme.cardBg, in: Capsule())
                                .foregroundColor(targetSeconds == sec ? .black : .white)
                        }
                    }
                }
                
                HStack(spacing: 18) {
                    Button(action: { stopTimer(); remainingSeconds = targetSeconds }) {
                        Text("重置").font(.headline.bold()).frame(width: 110, height: 50)
                            .background(AppTheme.cardBg, in: Capsule()).foregroundColor(.white)
                    }
                    Button(action: { isRunning ? stopTimer() : startTimer() }) {
                        Text(isRunning ? "暂停" : "开始计时").font(.headline.bold()).frame(width: 150, height: 50)
                            .background(isRunning ? AppTheme.liveRed : AppTheme.accent, in: Capsule())
                            .foregroundColor(isRunning ? .white : .black)
                    }
                }
                
                VStack(alignment: .leading, spacing: 10) {
                    Text("开拍前可视倒计时").font(.subheadline.bold()).foregroundColor(.gray)
                    Picker("倒计时", selection: $store.settings.countdownSeconds) {
                        Text("关闭").tag(0); Text("3 秒").tag(3); Text("5 秒").tag(5); Text("10 秒").tag(10)
                    }.pickerStyle(.segmented)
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
            if remainingSeconds > 0 { remainingSeconds -= 1 } else { stopTimer() }
        }
    }
    private func stopTimer() { isRunning = false; timer?.invalidate(); timer = nil }
}

struct AppSettingsView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var editingPlatform: LivePlatform? = nil
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PREFERENCES")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .foregroundColor(AppTheme.accent).tracking(3)
                        Text("全局设置")
                            .font(.system(size: 32, weight: .black)).foregroundColor(.white)
                    }
                    .padding(.top, 12)
                    
                    toggleCard(icon: "grid", title: "九宫格构图辅助线", isOn: $store.settings.showCompositionGrid)
                    toggleCard(icon: "text.line.first.and.arrowtriangle.forward", title: "提词阅读聚焦引导线", isOn: $store.settings.showReadingGuide)
                    toggleCard(icon: "eye.fill", title: "前置镜头眼神焦点提示", isOn: $store.settings.showEyeContactDot)
                    toggleCard(icon: "lock.rotation", title: "锁定屏幕方向", isOn: $store.settings.isOrientationLocked)
                    toggleCard(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "文字镜像翻转（分光镜）", isOn: $store.settings.mirrorText)
                    
                    Text("直播平台推流配置")
                        .font(.subheadline.bold()).foregroundColor(.gray).padding(.top, 6)
                    
                    ForEach(LivePlatform.allCases) { platform in
                        let hasKey = !store.settings.config(for: platform).streamKey.isEmpty
                        Button(action: { editingPlatform = platform }) {
                            HStack(spacing: 14) {
                                Image(systemName: platform.iconName)
                                    .font(.headline)
                                    .foregroundColor(Color(hex: platform.brandColorHex))
                                    .frame(width: 40, height: 40)
                                    .background(Color(hex: platform.brandColorHex).opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                                Text("\(platform.rawValue) 推流").font(.body.bold()).foregroundColor(.white)
                                Spacer()
                                Text(hasKey ? "已就绪" : "未配置").font(.caption).foregroundColor(hasKey ? AppTheme.micGreen : .gray)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.gray)
                            }
                            .padding(14)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppTheme.border, lineWidth: 1))
                        }
                    }
                    
                    Spacer(minLength: 100)
                }
                .padding(.horizontal, 18)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .sheet(item: $editingPlatform) { p in LivePlatformConfigSheet(platform: p).environmentObject(store) }
        }
    }
    
    private func toggleCard(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundColor(isOn.wrappedValue ? .black : AppTheme.accent)
                .frame(width: 40, height: 40)
                .background(isOn.wrappedValue ? AppTheme.accent : AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
            Text(title).font(.body.bold()).foregroundColor(.white)
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(AppTheme.accent)
        }
        .padding(14)
        .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(isOn.wrappedValue ? AppTheme.accent.opacity(0.4) : AppTheme.border, lineWidth: 1))
    }
}
