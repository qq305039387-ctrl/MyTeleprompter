import SwiftUI

struct HubCenterView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var editingPlatform: LivePlatform? = nil
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("直播中心").font(.system(size: 30, weight: .bold)).foregroundColor(.white)
                    
                    VStack(spacing: 10) {
                        ForEach(LivePlatform.allCases) { platform in
                            let cfg = store.settings.config(for: platform)
                            let configured = !cfg.streamKey.trimmingCharacters(in: .whitespaces).isEmpty
                            HStack(spacing: 12) {
                                Image(systemName: platform.iconName).font(.body.bold())
                                    .foregroundColor(Color(hex: platform.brandColorHex))
                                    .frame(width: 40, height: 40)
                                    .background(Color(hex: platform.brandColorHex).opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(platform.rawValue).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                                    Text(configured ? "已配置推流码" : "未配置").font(.caption2).foregroundColor(configured ? AppTheme.micGreen : .gray)
                                }
                                Spacer()
                                Button("配置") { editingPlatform = platform }
                                    .font(.caption.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(AppTheme.elevatedBg, in: Capsule()).foregroundColor(.white)
                                Button("开播") {
                                    store.settings.selectedLivePlatform = platform
                                    store.settings.studioMode = .live
                                    if let first = store.scripts.first { store.activeScriptForStudio = first }
                                }
                                .font(.caption.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 6)
                                .background(AppTheme.accent, in: Capsule()).foregroundColor(.black)
                            }
                            .padding(12)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.border, lineWidth: 0.8))
                        }
                    }
                    Spacer(minLength: 90)
                }.padding(.horizontal, 18).padding(.top, 10)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .sheet(item: $editingPlatform) { p in LivePlatformConfigSheet(platform: p).environmentObject(store) }
        }
    }
}

struct LivePlatformConfigSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    let platform: LivePlatform
    @State private var serverURL = ""; @State private var streamKey = ""
    
    var body: some View {
        NavigationStack {
            Form {
                Section("获取指引") { Text(platform.guideHint).font(.footnote).foregroundColor(.secondary) }
                Section("推流参数") {
                    TextField("服务器地址 (rtmp://...)", text: $serverURL).autocapitalization(.none).disableAutocorrection(true)
                    TextField("推流码 / 串流密钥", text: $streamKey).autocapitalization(.none).disableAutocorrection(true)
                }
                Section("画质") {
                    Picker("分辨率", selection: $store.settings.liveResolution720p) {
                        Text("720P 流畅").tag(true); Text("1080P 高清").tag(false)
                    }
                    Picker("码率", selection: $store.settings.liveBitrateKbps) {
                        Text("1500k").tag(1500); Text("2500k").tag(2500); Text("4000k").tag(4000); Text("6000k").tag(6000)
                    }
                }
            }
            .navigationTitle("\(platform.rawValue) 推流")
            .onAppear { let cfg = store.settings.config(for: platform); serverURL = cfg.serverURL; streamKey = cfg.streamKey }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.settings.setConfig(LiveStreamConfig(platform: platform, serverURL: serverURL, streamKey: streamKey))
                        store.settings.selectedLivePlatform = platform; dismiss()
                    }.foregroundColor(AppTheme.accent)
                }
            }
        }
    }
}

struct VisualTimerView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var targetSeconds = 60; @State private var remainingSeconds = 60
    @State private var isRunning = false; @State private var timer: Timer? = nil
    var progress: Double { targetSeconds > 0 ? Double(remainingSeconds) / Double(targetSeconds) : 0 }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                HStack { Text("计时器").font(.system(size: 30, weight: .bold)).foregroundColor(.white); Spacer() }
                    .padding(.horizontal, 18).padding(.top, 10)
                
                ZStack {
                    Circle().stroke(Color.white.opacity(0.08), lineWidth: 12)
                    Circle().trim(from: 0, to: progress)
                        .stroke(remainingSeconds <= 10 ? AppTheme.liveRed : AppTheme.accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.linear(duration: 0.25), value: progress)
                    Text(String(format: "%02d:%02d", remainingSeconds / 60, remainingSeconds % 60))
                        .font(.system(size: 48, weight: .semibold, design: .monospaced)).foregroundColor(.white)
                }.frame(width: 210, height: 210)
                
                HStack(spacing: 8) {
                    ForEach([30, 60, 120, 180, 300], id: \.self) { sec in
                        Button(sec >= 60 ? "\(sec / 60)分" : "\(sec)秒") {
                            stopTimer(); targetSeconds = sec; remainingSeconds = sec
                        }
                        .font(.caption.weight(.medium)).padding(.horizontal, 13).padding(.vertical, 7)
                        .background(targetSeconds == sec ? Color.white : AppTheme.cardBg, in: Capsule())
                        .foregroundColor(targetSeconds == sec ? .black : .white)
                    }
                }
                
                HStack(spacing: 14) {
                    Button("重置") { stopTimer(); remainingSeconds = targetSeconds }
                        .font(.subheadline.weight(.medium)).frame(width: 100, height: 46)
                        .background(AppTheme.cardBg, in: Capsule()).foregroundColor(.white)
                    Button(isRunning ? "暂停" : "开始") { isRunning ? stopTimer() : startTimer() }
                        .font(.subheadline.weight(.semibold)).frame(width: 140, height: 46)
                        .background(isRunning ? AppTheme.liveRed : AppTheme.accent, in: Capsule())
                        .foregroundColor(isRunning ? .white : .black)
                }
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("开拍前可视倒计时").font(.caption).foregroundColor(AppTheme.textSecondary)
                    Picker("倒计时", selection: $store.settings.countdownSeconds) {
                        Text("关").tag(0); Text("3秒").tag(3); Text("5秒").tag(5); Text("10秒").tag(10)
                    }.pickerStyle(.segmented)
                }.padding(14).background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 14)).padding(.horizontal, 18)
                Spacer()
            }.background(AppTheme.bg.ignoresSafeArea())
        }
    }
    private func startTimer() {
        if remainingSeconds == 0 { remainingSeconds = targetSeconds }
        isRunning = true; timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            if remainingSeconds > 0 { remainingSeconds -= 1 } else { stopTimer() }
        }
    }
    private func stopTimer() { isRunning = false; timer?.invalidate(); timer = nil }
}

struct AppSettingsView: View {
    @EnvironmentObject var store: ScriptStore
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("设置").font(.system(size: 30, weight: .bold)).foregroundColor(.white).padding(.top, 10)
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("录像画质与帧率").font(.caption).foregroundColor(AppTheme.textSecondary)
                        Picker("性能", selection: $store.settings.performanceTier) {
                            ForEach(PerformanceTier.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                    }
                    .padding(14).background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.border, lineWidth: 0.8))
                    
                    toggleRow("顶部显示帧率与温度", isOn: $store.settings.showPerformanceHUD)
                    toggleRow("九宫格构图辅助线", isOn: $store.settings.showCompositionGrid)
                    toggleRow("提词阅读引导线", isOn: $store.settings.showReadingGuide)
                    toggleRow("前置镜头眼神焦点", isOn: $store.settings.showEyeContactDot)
                    toggleRow("锁定屏幕方向", isOn: $store.settings.isOrientationLocked)
                    toggleRow("文字镜像翻转（分光镜）", isOn: $store.settings.mirrorText)
                    Spacer(minLength: 90)
                }.padding(.horizontal, 18)
            }.background(AppTheme.bg.ignoresSafeArea())
        }
    }
    
    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.subheadline).foregroundColor(.white).tint(AppTheme.accent)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.border, lineWidth: 0.8))
    }
}
