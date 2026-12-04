import AVFoundation
import Speech
import Photos
import Combine
import UIKit

/// 纯净原生版核心引擎：
/// - 录像模式：100% 苹果原生 AVCaptureVideoPreviewLayer + AVCaptureMovieFileOutput（零 Metal、零 AVAudioEngine 冲突、绝不闪退）
/// - 后置变焦：优先调用 iPhone 三摄虚拟镜头（builtInTripleCamera），无缝支持 0.5x / 1x / 2x / 3x / 5x 快捷切换与双指捏合缩放
/// - 语音跟随：自动将长段拆分为 12~14 字短句，严格每次只往下推进 1 行（连续字词 + 中文拼音容错）
class TeleprompterEngine: NSObject, ObservableObject {
    @Published var scriptText: String = ""
    @Published var currentLineIndex: Int = 0
    @Published var scrollOffset: CGFloat = 0
    
    @Published var isScrolling: Bool = false
    @Published var isRecording: Bool = false
    @Published var isLiveStreaming: Bool = false
    @Published var liveState: RTMPState = .idle
    @Published var liveBitrateKbps: Double = 0
    @Published var liveElapsedSeconds: Int = 0
    
    @Published var countdownValue: Int = 0
    @Published var micLevel: Float = 0.0
    @Published var statusMessage: String = "就绪"
    @Published var isFrontCamera: Bool = true
    
    // 后置摄像头变焦状态（UI 显示倍率：如 0.5x / 1.0x / 2.0x / 5.0x）
    @Published var displayZoomFactor: CGFloat = 1.0
    @Published var availableZoomPresets: [CGFloat] = [1.0, 2.0, 3.0]
    private var activeVideoDevice: AVCaptureDevice?
    private var zoomBaseFactor: CGFloat = 1.0 // 虚拟三摄上 1x 广角对应的底层 videoZoomFactor（通常为 2.0）
    private var pinchStartDisplayZoom: CGFloat = 1.0
    
    /// 自动将长段落按标点与 12~14 字拆分为单行，保证语音跟随严格一行一行推进
    var scriptLines: [String] {
        let rawParagraphs = scriptText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        
        var result: [String] = []
        let breakPunctuation = CharacterSet(charactersIn: "。！？；，、,!?;")
        let maxLineChars = 14
        
        for para in rawParagraphs {
            var current = ""
            for ch in para {
                current.append(ch)
                let isPunct = ch.unicodeScalars.allSatisfy { breakPunctuation.contains($0) }
                if (isPunct && current.count >= 6) || current.count >= maxLineChars {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { result.append(trimmed) }
                    current = ""
                }
            }
            let remainder = current.trimmingCharacters(in: .whitespaces)
            if !remainder.isEmpty {
                if remainder.count <= 3, let last = result.last, last.count + remainder.count <= maxLineChars + 2 {
                    result[result.count - 1] = last + remainder
                } else {
                    result.append(remainder)
                }
            }
        }
        return result
    }
    
    // 100% 原生相机管线
    let captureSession = AVCaptureSession()
    private let movieFileOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.myteleprompter.sessionQueue")
    private let liveVideoQueue = DispatchQueue(label: "com.myteleprompter.liveVideoQueue", qos: .userInteractive)
    private let audioDataQueue = DispatchQueue(label: "com.myteleprompter.audioDataQueue")
    private let rtmpStreamer = RTMPStreamer()
    
    // 纯录音组件
    private var audioRecorder: AVAudioRecorder?
    
    // VoiceGlide 语音识别
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let standaloneAudioEngine = AVAudioEngine()
    private var isUsingStandaloneAudioEngine = false
    private var lastLineAdvanceTime: Date = .distantPast
    private var lastMatchedSpokenCount: Int = 0
    
    private var countdownTimer: Timer?
    private var scrollTimer: Timer?
    private var liveDurationTimer: Timer?
    private var currentSettings: PromptSettings = PromptSettings()
    
    override init() {
        super.init()
        SFSpeechRecognizer.requestAuthorization { _ in }
        
        rtmpStreamer.onStateChanged = { [weak self] state in
            guard let self = self else { return }
            self.liveState = state
            switch state {
            case .idle: self.isLiveStreaming = false; self.stopLiveTimer()
            case .connecting: self.statusMessage = "正在连接推流..."
            case .live: self.isLiveStreaming = true; self.statusMessage = "直播中"; self.startLiveTimer()
            case .error(let msg): self.isLiveStreaming = false; self.statusMessage = msg; self.stopLiveTimer()
            }
        }
        rtmpStreamer.onBitrateUpdate = { [weak self] kbps in self?.liveBitrateKbps = kbps }
    }
    
    // MARK: - 相机生命周期
    func startCameraForMode(settings: PromptSettings) {
        self.currentSettings = settings
        self.isFrontCamera = settings.isFrontCamera
        guard settings.studioMode == .video || settings.studioMode == .live else {
            stopCamera()
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.statusMessage = "未获得相机权限" }
                return
            }
            self.sessionQueue.async {
                self.configureCaptureSession(
                    front: settings.isFrontCamera,
                    isLiveMode: settings.studioMode == .live,
                    quality: settings.videoQuality,
                    live720p: settings.liveResolution720p
                )
                if !self.captureSession.isRunning {
                    self.captureSession.startRunning()
                }
            }
        }
    }
    
    func stopCamera() {
        sessionQueue.async {
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
        }
    }
    
    private func configureCaptureSession(front: Bool, isLiveMode: Bool, quality: VideoQuality, live720p: Bool) {
        captureSession.beginConfiguration()
        
        // 移除旧输入输出，干净配置
        for input in captureSession.inputs { captureSession.removeInput(input) }
        for output in captureSession.outputs { captureSession.removeOutput(output) }
        
        // 分辨率预设
        if isLiveMode {
            captureSession.sessionPreset = live720p ? .hd1280x720 : .hd1920x1080
        } else {
            let desired: AVCaptureSession.Preset = (quality == .uhd4k) ? .hd4K3840x2160 : .hd1920x1080
            captureSession.sessionPreset = captureSession.canSetSessionPreset(desired) ? desired : .hd1920x1080
        }
        
        // 选择摄像头：后置优先使用三摄/双广角虚拟镜头，实现丝滑 0.5x ~ 5x 无缝变焦
        let videoDevice = selectCameraDevice(front: front)
        self.activeVideoDevice = videoDevice
        
        if let device = videoDevice, let videoInput = try? AVCaptureDeviceInput(device: device), captureSession.canAddInput(videoInput) {
            captureSession.addInput(videoInput)
            setupZoomCapabilities(for: device, isFront: front)
        }
        
        // 音频输入
        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           captureSession.canAddInput(audioInput) {
            captureSession.addInput(audioInput)
        }
        
        // 根据模式挂载对应输出（录像用原生 MovieFileOutput；直播用 VideoDataOutput）
        if isLiveMode {
            videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.setSampleBufferDelegate(self, queue: liveVideoQueue)
            if captureSession.canAddOutput(videoDataOutput) {
                captureSession.addOutput(videoDataOutput)
            }
            if let conn = videoDataOutput.connection(with: .video), conn.isVideoOrientationSupported {
                conn.videoOrientation = currentAVOrientation()
                if front && conn.isVideoMirroringSupported { conn.isVideoMirrored = true }
            }
        } else {
            if captureSession.canAddOutput(movieFileOutput) {
                captureSession.addOutput(movieFileOutput)
            }
        }
        
        // 挂载原生音频数据输出（供音量条、离线声控识别及直播推流使用，绝不与 AVAudioEngine 冲突）
        audioDataOutput.setSampleBufferDelegate(self, queue: audioDataQueue)
        if captureSession.canAddOutput(audioDataOutput) {
            captureSession.addOutput(audioDataOutput)
        }
        
        captureSession.commitConfiguration()
    }
    
    private func selectCameraDevice(front: Bool) -> AVCaptureDevice? {
        if front {
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        // 后置按优先级选择支持多镜头变焦的虚拟设备
        let rearTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: rearTypes, mediaType: .video, position: .back)
        return discovery.devices.first
    }
    
    // MARK: - 后置摄像头变焦控制
    private func setupZoomCapabilities(for device: AVCaptureDevice, isFront: Bool) {
        if isFront {
            zoomBaseFactor = 1.0
            DispatchQueue.main.async {
                self.displayZoomFactor = 1.0
                self.availableZoomPresets = [1.0]
            }
            return
        }
        
        // 识别是否包含超广角（三摄/双广角设备的第一个切换点通常为 2.0，即广角 1x）
        let hasUltraWide = (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera)
        let base: CGFloat = (hasUltraWide && (device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1.0) >= 1.9) ? 2.0 : 1.0
        self.zoomBaseFactor = base
        
        // 默认切到 1x 标准广角
        try? device.lockForConfiguration()
        let clampedInitial = max(device.minAvailableVideoZoomFactor, min(base, device.maxAvailableVideoZoomFactor))
        device.videoZoomFactor = clampedInitial
        device.unlockForConfiguration()
        
        let maxDisplay = min(10.0, device.maxAvailableVideoZoomFactor / base)
        var presets: [CGFloat] = []
        if hasUltraWide { presets.append(0.5) }
        presets.append(1.0)
        if maxDisplay >= 2.0 { presets.append(2.0) }
        if maxDisplay >= 3.0 { presets.append(3.0) }
        if maxDisplay >= 5.0 { presets.append(5.0) }
        
        DispatchQueue.main.async {
            self.displayZoomFactor = 1.0
            self.availableZoomPresets = presets
        }
    }
    
    /// 点击快捷档位切换变焦（平滑过渡）
    func setZoom(displayFactor: CGFloat, animated: Bool = true) {
        guard !isFrontCamera else { return }
        sessionQueue.async {
            guard let device = self.activeVideoDevice else { return }
            let targetDeviceZoom = max(
                device.minAvailableVideoZoomFactor,
                min(displayFactor * self.zoomBaseFactor, min(device.maxAvailableVideoZoomFactor, self.zoomBaseFactor * 10.0))
            )
            do {
                try device.lockForConfiguration()
                if animated {
                    device.ramp(toVideoZoomFactor: targetDeviceZoom, withRate: 8.0)
                } else {
                    device.cancelVideoZoomRamp()
                    device.videoZoomFactor = targetDeviceZoom
                }
                device.unlockForConfiguration()
                let actualDisplay = targetDeviceZoom / self.zoomBaseFactor
                DispatchQueue.main.async {
                    self.displayZoomFactor = actualDisplay
                }
            } catch {}
        }
    }
    
    /// 双指捏合实时变焦
    func handlePinchZoom(scale: CGFloat, isBegan: Bool) {
        guard !isFrontCamera else { return }
        if isBegan {
            pinchStartDisplayZoom = displayZoomFactor
            return
        }
        let target = pinchStartDisplayZoom * scale
        setZoom(displayFactor: target, animated: false)
    }
    
    func flipCamera() {
        guard !isRecording else { statusMessage = "录制中无法切换镜头"; return }
        isFrontCamera.toggle()
        currentSettings.isFrontCamera = isFrontCamera
        sessionQueue.async {
            self.configureCaptureSession(
                front: self.isFrontCamera,
                isLiveMode: self.currentSettings.studioMode == .live,
                quality: self.currentSettings.videoQuality,
                live720p: self.currentSettings.liveResolution720p
            )
            DispatchQueue.main.async {
                self.statusMessage = self.isFrontCamera ? "前置镜头" : "后置镜头（支持变焦）"
            }
        }
    }
    
    // MARK: - 字幕滚动控制
    func toggleScrolling(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling { stopScrollingOnly() } else { startScrollingOnly(settings: settings) }
    }
    
    func startScrollingOnly(settings: PromptSettings) {
        self.currentSettings = settings
        isScrolling = true
        let cameraActive = (settings.studioMode == .video || settings.studioMode == .live)
        switch settings.scrollMode {
        case .voice:
            startSpeechRecognition(useStandaloneEngine: !cameraActive)
        case .fixedSpeed:
            startAutoScroll(pixelsPerSecond: settings.fixedSpeed)
        case .wpm:
            startAutoScroll(pixelsPerSecond: max(12.0, (settings.wordsPerMinute / 60.0) * (settings.fontSize * 0.16)))
        }
    }
    
    func stopScrollingOnly() {
        scrollTimer?.invalidate(); scrollTimer = nil
        stopSpeechRecognition()
        isScrolling = false
    }
    
    func updateSpeedLive(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling && settings.scrollMode != .voice { startScrollingOnly(settings: settings) }
    }
    
    // MARK: - 主按钮动作（录像 / 直播 / 录音 / 纯提词）
    func triggerPrimaryAction(settings: PromptSettings) {
        self.currentSettings = settings
        if isRecording || isLiveStreaming || countdownValue > 0 || (settings.studioMode == .teleprompter && isScrolling) {
            stopAll(); return
        }
        if settings.countdownSeconds > 0 {
            startCountdown(seconds: settings.countdownSeconds) { [weak self] in self?.beginPrimaryMode(settings: settings) }
        } else { beginPrimaryMode(settings: settings) }
    }
    
    private func beginPrimaryMode(settings: PromptSettings) {
        switch settings.studioMode {
        case .video:
            startNativeVideoRecording()
            startScrollingOnly(settings: settings)
        case .teleprompter:
            startScrollingOnly(settings: settings)
            statusMessage = "提词滚动中"
        case .audio:
            startAudioOnlyRecording()
            startScrollingOnly(settings: settings)
        case .live:
            let cfg = settings.config(for: settings.selectedLivePlatform)
            let w: Int32 = settings.liveResolution720p ? 720 : 1080
            let h: Int32 = settings.liveResolution720p ? 1280 : 1920
            rtmpStreamer.start(serverURL: cfg.serverURL, streamKey: cfg.streamKey, width: w, height: h, bitrateKbps: settings.liveBitrateKbps)
            startScrollingOnly(settings: settings)
        }
    }
    
    private func startNativeVideoRecording() {
        sessionQueue.async {
            guard !self.movieFileOutput.isRecording else { return }
            if let conn = self.movieFileOutput.connection(with: .video), conn.isVideoOrientationSupported {
                conn.videoOrientation = self.currentAVOrientation()
                if self.isFrontCamera && conn.isVideoMirroringSupported {
                    conn.isVideoMirrored = true
                }
            }
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("tp_native_\(Int(Date().timeIntervalSince1970)).mov")
            try? FileManager.default.removeItem(at: outURL)
            self.movieFileOutput.startRecording(to: outURL, recordingDelegate: self)
            DispatchQueue.main.async {
                self.isRecording = true
                self.statusMessage = "录制中..."
            }
        }
    }
    
    func stopAll() {
        countdownTimer?.invalidate(); countdownTimer = nil; countdownValue = 0
        stopScrollingOnly()
        
        if isRecording {
            if audioRecorder?.isRecording == true {
                audioRecorder?.stop()
                statusMessage = "录音已保存"
            } else {
                sessionQueue.async {
                    if self.movieFileOutput.isRecording {
                        self.movieFileOutput.stopRecording()
                    }
                }
            }
            isRecording = false
        }
        
        if isLiveStreaming || liveState == .connecting {
            rtmpStreamer.stop()
            statusMessage = "直播已结束"
        }
    }
    
    func resetProgress() {
        currentLineIndex = 0; scrollOffset = 0
        lastLineAdvanceTime = .distantPast; lastMatchedSpokenCount = 0
    }
    
    private func startCountdown(seconds: Int, completion: @escaping () -> Void) {
        countdownValue = seconds; countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self = self else { return }
            if self.countdownValue > 1 { self.countdownValue -= 1 } else { t.invalidate(); self.countdownValue = 0; completion() }
        }
    }
    
    private func startLiveTimer() {
        liveElapsedSeconds = 0; liveDurationTimer?.invalidate()
        liveDurationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.liveElapsedSeconds += 1 }
    }
    private func stopLiveTimer() { liveDurationTimer?.invalidate(); liveDurationTimer = nil }
    
    private func startAudioOnlyRecording() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = docs.appendingPathComponent("audio_\(Int(Date().timeIntervalSince1970)).m4a")
        audioRecorder = try? AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
        audioRecorder?.record()
        isRecording = true
        statusMessage = "录音中..."
    }
    
    private func startAutoScroll(pixelsPerSecond: Double) {
        scrollTimer?.invalidate()
        let step = CGFloat(pixelsPerSecond * 0.03)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in self?.scrollOffset += step }
    }
    
    // MARK: - VoiceGlide 严格逐行语音跟随（绝不整段跳过去）
    private func startSpeechRecognition(useStandaloneEngine: Bool) {
        stopSpeechRecognition()
        lastLineAdvanceTime = .distantPast
        lastMatchedSpokenCount = 0
        
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if speechRecognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        self.recognitionRequest = request
        
        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let self = self, let result = result else { return }
            self.matchSpokenTextToScript(result.bestTranscription.formattedString)
        }
        
        // 仅在纯提词/纯录音模式（未开相机时）才启动独立 AVAudioEngine，且先申请权限
        if useStandaloneEngine {
            AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
                guard granted, let self = self else { return }
                DispatchQueue.main.async {
                    let session = AVAudioSession.sharedInstance()
                    try? session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
                    try? session.setActive(true, options: .notifyOthersOnDeactivation)
                    let inputNode = self.standaloneAudioEngine.inputNode
                    inputNode.removeTap(onBus: 0)
                    inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                        self?.recognitionRequest?.append(buffer)
                        self?.updateMicLevel(from: buffer)
                    }
                    self.standaloneAudioEngine.prepare()
                    if (try? self.standaloneAudioEngine.start()) != nil {
                        self.isUsingStandaloneAudioEngine = true
                    }
                }
            }
        } else {
            isUsingStandaloneAudioEngine = false
        }
    }
    
    private func stopSpeechRecognition() {
        if isUsingStandaloneAudioEngine {
            standaloneAudioEngine.inputNode.removeTap(onBus: 0)
            standaloneAudioEngine.stop()
            isUsingStandaloneAudioEngine = false
        }
        recognitionRequest?.endAudio(); recognitionTask?.cancel()
        recognitionRequest = nil; recognitionTask = nil
    }
    
    private func matchSpokenTextToScript(_ spokenText: String) {
        let cleanSpoken = normalizeForMatch(spokenText)
        guard cleanSpoken.count >= lastMatchedSpokenCount + 2 else { return }
        guard Date().timeIntervalSince(lastLineAdvanceTime) >= 0.55 else { return }
        
        let lines = scriptLines
        guard currentLineIndex < lines.count - 1 else { return }
        
        let recentTail = String(cleanSpoken.suffix(7))
        let currentLine = normalizeForMatch(lines[currentLineIndex])
        let nextIndex = currentLineIndex + 1
        let nextLine = normalizeForMatch(lines[nextIndex])
        
        var shouldAdvanceOneLine = false
        
        // 判定 A：读到当前行末尾
        if currentLine.count >= 3 {
            let tailLen = min(currentLine.count, max(3, Int(Double(currentLine.count) * 0.45)))
            let minMatch = currentLine.count <= 4 ? 2 : 3
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: String(currentLine.suffix(tailLen)), minChars: minMatch) {
                shouldAdvanceOneLine = true
            }
        }
        
        // 判定 B：开口读下一行前半句
        if !shouldAdvanceOneLine && !nextLine.isEmpty {
            let headLen = min(nextLine.count, 8)
            let reqLen = nextLine.count <= 3 ? max(2, nextLine.count) : 3
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: String(nextLine.prefix(headLen)), minChars: reqLen) {
                shouldAdvanceOneLine = true
            }
        }
        
        // 严格每次只往下推进 1 行
        if shouldAdvanceOneLine {
            lastLineAdvanceTime = Date()
            lastMatchedSpokenCount = cleanSpoken.count
            DispatchQueue.main.async { self.currentLineIndex = nextIndex }
        }
    }
    
    private func normalizeForMatch(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
    }
    private func hasContiguousMatch(spoken: String, in target: String, minLength: Int) -> Bool {
        guard spoken.count >= minLength, target.count >= minLength, minLength > 0 else { return false }
        let chars = Array(spoken)
        for i in 0...(chars.count - minLength) { if target.contains(String(chars[i..<(i + minLength)])) { return true } }
        return false
    }
    private func hasContiguousOrPinyinMatch(spoken: String, in target: String, minChars: Int) -> Bool {
        if hasContiguousMatch(spoken: spoken, in: target, minLength: minChars) { return true }
        guard spoken.count >= minChars, target.count >= minChars else { return false }
        let chars = Array(spoken); let targetPinyin = toCompactPinyin(target)
        guard !targetPinyin.isEmpty else { return false }
        for i in 0...(chars.count - minChars) {
            let subPinyin = toCompactPinyin(String(chars[i..<(i + minChars)]))
            if subPinyin.count >= (minChars * 2) && targetPinyin.contains(subPinyin) { return true }
        }
        return false
    }
    private func toCompactPinyin(_ text: String) -> String {
        guard let latin = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) else { return "" }
        return String(latin.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
    }
    
    private func currentAVOrientation() -> AVCaptureVideoOrientation {
        var orientation: AVCaptureVideoOrientation = .portrait
        let work = {
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                switch scene.interfaceOrientation {
                case .landscapeLeft: orientation = .landscapeLeft
                case .landscapeRight: orientation = .landscapeRight
                case .portraitUpsideDown: orientation = .portraitUpsideDown
                default: orientation = .portrait
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        return orientation
    }
    
    private func updateMicLevel(from buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0] else { return }
        let len = Int(buffer.frameLength); guard len > 0 else { return }
        var sum: Float = 0
        for i in stride(from: 0, to: len, by: 4) { sum += ch[i] * ch[i] }
        let norm = min(1.0, max(0.0, sqrt(sum / Float(max(1, len / 4))) * 7.5))
        DispatchQueue.main.async { self.micLevel = norm }
    }
    
    private func updateMicLevel(from sampleBuffer: CMSampleBuffer) {
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &blockBuffer
        )
        guard status == noErr, let data = audioBufferList.mBuffers.mData else { return }
        let count = Int(audioBufferList.mBuffers.mDataByteSize) / MemoryLayout<Int16>.size
        guard count > 0 else { return }
        let samples = data.bindMemory(to: Int16.self, capacity: count)
        var sum: Float = 0
        let step = max(1, count / 128)
        var sampled = 0
        for i in stride(from: 0, to: count, by: step) {
            let val = Float(samples[i]) / Float(Int16.max)
            sum += val * val; sampled += 1
        }
        let norm = min(1.0, max(0.0, sqrt(sum / Float(max(1, sampled))) * 6.5))
        DispatchQueue.main.async { self.micLevel = norm }
    }
}

// MARK: - 原生录像完成回调（自动保存到相册）
extension TeleprompterEngine: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        if let error = error {
            DispatchQueue.main.async { self.statusMessage = "录制异常: \(error.localizedDescription)" }
            return
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outputFileURL)
        }) { saved, _ in
            try? FileManager.default.removeItem(at: outputFileURL)
            DispatchQueue.main.async {
                self.statusMessage = saved ? "视频已保存至相册" : "相册保存失败，请检查权限"
            }
        }
    }
}

// MARK: - 原生音频/直播视频代理
extension TeleprompterEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output == videoDataOutput {
            if isLiveStreaming {
                rtmpStreamer.appendVideoSampleBuffer(sampleBuffer)
            }
        } else if output == audioDataOutput {
            updateMicLevel(from: sampleBuffer)
            if !isUsingStandaloneAudioEngine {
                recognitionRequest?.appendAudioSampleBuffer(sampleBuffer)
            }
            if isLiveStreaming {
                rtmpStreamer.appendAudioSampleBuffer(sampleBuffer)
            }
        }
    }
}
