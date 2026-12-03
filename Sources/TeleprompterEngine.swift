import AVFoundation
import Speech
import Photos
import Combine
import UIKit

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
    
    // v6.0 实时性能与控温监控
    @Published var currentFPS: Int = 0
    @Published var thermalLabel: String = "正常"
    @Published var hasLoadedFacePhoto: Bool = false
    @Published var facePhotoStatus: String = "尚未选择换脸照片"
    
    var scriptLines: [String] {
        scriptText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    
    // 视觉与音频引擎
    let beautyEngine = BeautyFilterEngine()
    let voiceEngine = VoiceChangerEngine()
    weak var metalPreviewView: MetalPreviewView?
    
    var currentBeautySettings: BeautySettings = BeautySettings()
    var currentFaceSwapSettings: FaceSwapSettings = FaceSwapSettings()
    var currentPerformanceTier: PerformanceTier = .balanced1080p30
    
    // 相机（仅采集视频，音频交由 VoiceChangerEngine 统一低延迟管理，彻底消除音频冲突）
    let captureSession = AVCaptureSession()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.teleprompter.sessionQueue")
    private let videoProcessQueue = DispatchQueue(label: "com.teleprompter.videoQueue", qos: .userInteractive)
    private var isSessionConfigured = false
    private let rtmpStreamer = RTMPStreamer()
    
    // 本地视频写入器
    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioWriterInput: AVAssetWriterInput?
    private var isWritingSessionStarted = false
    private var recordingOutputURL: URL?
    private let writerLock = NSLock()
    
    // 纯录音文件（支持变声直录）
    private var audioRecordFile: AVAudioFile?
    private let audioFileLock = NSLock()
    
    // VoiceGlide 语音识别
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    
    // 定时器 & FPS 统计
    private var countdownTimer: Timer?
    private var scrollTimer: Timer?
    private var liveDurationTimer: Timer?
    private var fpsFrameCount: Int = 0
    private var lastFPSTick: Date = Date()
    private var currentSettings: PromptSettings = PromptSettings()
    
    override init() {
        super.init()
        captureSession.automaticallyConfiguresApplicationAudioSession = false
        SFSpeechRecognizer.requestAuthorization { _ in }
        
        // 连接统一变声引擎回调
        voiceEngine.onMicLevel = { [weak self] level in
            self?.micLevel = level
        }
        voiceEngine.onRawBuffer = { [weak self] rawBuf in
            // 原始干声喂给语音跟随识别，变声也不影响识别率
            self?.recognitionRequest?.append(rawBuf)
        }
        voiceEngine.onProcessedBuffer = { [weak self] processedBuf, sampleBuffer in
            guard let self = self else { return }
            let pts = CMClockGetTime(CMClockGetHostTimeClock())
            
            // 1. 写入本地变声视频
            if let sb = sampleBuffer {
                self.writerLock.lock()
                if let writer = self.assetWriter, writer.status == .writing, self.isWritingSessionStarted,
                   let aInput = self.audioWriterInput, aInput.isReadyForMoreMediaData {
                    aInput.append(sb)
                }
                self.writerLock.unlock()
            }
            
            // 2. 写入纯录音文件
            self.audioFileLock.lock()
            if let file = self.audioRecordFile {
                try? file.write(from: processedBuf)
            }
            self.audioFileLock.unlock()
            
            // 3. 推流变声后的声音到直播间
            if self.isLiveStreaming {
                self.rtmpStreamer.appendProcessedAudioBuffer(processedBuf, presentationTime: pts)
            }
        }
        
        rtmpStreamer.onStateChanged = { [weak self] state in
            guard let self = self else { return }
            self.liveState = state
            switch state {
            case .idle:
                self.isLiveStreaming = false; self.stopLiveTimer()
            case .connecting:
                self.statusMessage = "正在连接推流服务器..."
            case .live:
                self.isLiveStreaming = true; self.statusMessage = "直播推流中"; self.startLiveTimer()
            case .error(let msg):
                self.isLiveStreaming = false; self.statusMessage = msg; self.stopLiveTimer()
            }
        }
        rtmpStreamer.onBitrateUpdate = { [weak self] kbps in
            self?.liveBitrateKbps = kbps
        }
    }
    
    // MARK: - 启动/停止音频与相机
    func startStudioIO(settings: PromptSettings) {
        self.currentSettings = settings
        self.currentBeautySettings = settings.beauty
        self.currentFaceSwapSettings = settings.faceSwap
        self.currentPerformanceTier = settings.performanceTier
        
        voiceEngine.start(settings: settings.voiceChanger)
        
        if settings.studioMode == .video || settings.studioMode == .live {
            startCamera(front: settings.isFrontCamera, tier: settings.performanceTier)
        } else {
            stopCamera()
        }
    }
    
    func stopStudioIO() {
        stopAll()
        stopCamera()
        voiceEngine.stop()
    }
    
    func startCamera(front: Bool, tier: PerformanceTier) {
        self.isFrontCamera = front
        self.currentPerformanceTier = tier
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.statusMessage = "未获得相机权限" }
                return
            }
            self.sessionQueue.async {
                self.configureCaptureSession(front: front, tier: tier)
                if !self.captureSession.isRunning {
                    self.captureSession.startRunning()
                }
            }
        }
    }
    
    func stopCamera() {
        sessionQueue.async {
            if self.captureSession.isRunning { self.captureSession.stopRunning() }
        }
    }
    
    private func configureCaptureSession(front: Bool, tier: PerformanceTier) {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = (tier == .eco720p30) ? .hd1280x720 : .hd1920x1080
        
        for input in captureSession.inputs { captureSession.removeInput(input) }
        
        let position: AVCaptureDevice.Position = front ? .front : .back
        if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            if let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
               captureSession.canAddInput(videoInput) {
                captureSession.addInput(videoInput)
            }
            // 配置目标帧率（支持 iPhone 15 Pro Max 60fps）
            try? videoDevice.lockForConfiguration()
            let desiredFPS = Double(tier.targetFPS)
            let supportsFPS = videoDevice.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= desiredFPS && desiredFPS <= $0.maxFrameRate
            }
            if supportsFPS {
                videoDevice.activeVideoMinFrameDuration = CMTime(value: 1, timescale: tier.targetFPS)
                videoDevice.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: tier.targetFPS)
            }
            videoDevice.unlockForConfiguration()
        }
        
        if !captureSession.outputs.contains(videoDataOutput) {
            videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.setSampleBufferDelegate(self, queue: videoProcessQueue)
            if captureSession.canAddOutput(videoDataOutput) { captureSession.addOutput(videoDataOutput) }
        }
        
        if let conn = videoDataOutput.connection(with: .video), conn.isVideoOrientationSupported {
            conn.videoOrientation = .portrait
            if front && conn.isVideoMirroringSupported { conn.isVideoMirrored = true }
        }
        
        captureSession.commitConfiguration()
        isSessionConfigured = true
    }
    
    func flipCamera() {
        guard !isRecording else { statusMessage = "录制中无法切换镜头"; return }
        isFrontCamera.toggle()
        sessionQueue.async {
            self.configureCaptureSession(front: self.isFrontCamera, tier: self.currentPerformanceTier)
            DispatchQueue.main.async {
                self.statusMessage = self.isFrontCamera ? "前置镜头" : "后置镜头"
            }
        }
    }
    
    func loadSwapFacePhoto(_ image: UIImage) {
        facePhotoStatus = "正在识别人脸..."
        beautyEngine.loadSourceFace(from: image) { [weak self] ok, msg in
            self?.hasLoadedFacePhoto = ok
            self?.facePhotoStatus = msg
            self?.statusMessage = msg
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
        switch settings.scrollMode {
        case .voice: startSpeechRecognition()
        case .fixedSpeed: startAutoScroll(pixelsPerSecond: settings.fixedSpeed)
        case .wpm:
            let cps = settings.wordsPerMinute / 60.0
            startAutoScroll(pixelsPerSecond: max(12.0, cps * (settings.fontSize * 0.16)))
        }
    }
    
    func stopScrollingOnly() {
        scrollTimer?.invalidate(); scrollTimer = nil
        stopSpeechRecognition()
        isScrolling = false
    }
    
    func updateSpeedLive(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling && settings.scrollMode != .voice {
            startScrollingOnly(settings: settings)
        }
    }
    
    // MARK: - 主操作（录制 / 直播 / 录音 / 纯提词）
    func triggerPrimaryAction(settings: PromptSettings) {
        self.currentSettings = settings
        if isRecording || isLiveStreaming || countdownValue > 0 || (settings.studioMode == .teleprompter && isScrolling) {
            stopAll(); return
        }
        if settings.countdownSeconds > 0 {
            startCountdown(seconds: settings.countdownSeconds) { [weak self] in
                self?.beginPrimaryMode(settings: settings)
            }
        } else {
            beginPrimaryMode(settings: settings)
        }
    }
    
    private func beginPrimaryMode(settings: PromptSettings) {
        switch settings.studioMode {
        case .video:
            startVideoRecording(tier: settings.performanceTier)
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
    
    func stopAll() {
        countdownTimer?.invalidate(); countdownTimer = nil; countdownValue = 0
        stopScrollingOnly()
        
        if isRecording {
            audioFileLock.lock()
            let wasAudioOnly = (audioRecordFile != nil)
            audioRecordFile = nil
            audioFileLock.unlock()
            
            if wasAudioOnly {
                statusMessage = "变声录音已保存"
            } else {
                stopVideoRecording()
            }
            isRecording = false
        }
        
        if isLiveStreaming || liveState == .connecting {
            rtmpStreamer.stop()
            statusMessage = "直播已结束"
        }
    }
    
    func resetProgress() { currentLineIndex = 0; scrollOffset = 0 }
    
    private func startCountdown(seconds: Int, completion: @escaping () -> Void) {
        countdownValue = seconds
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else { return }
            if self.countdownValue > 1 { self.countdownValue -= 1 }
            else { timer.invalidate(); self.countdownValue = 0; completion() }
        }
    }
    
    private func startLiveTimer() {
        liveElapsedSeconds = 0
        liveDurationTimer?.invalidate()
        liveDurationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.liveElapsedSeconds += 1
        }
    }
    private func stopLiveTimer() { liveDurationTimer?.invalidate(); liveDurationTimer = nil }
    
    // MARK: - 美颜+换脸+变声视频录制 (AVAssetWriter)
    private func startVideoRecording(tier: PerformanceTier) {
        writerLock.lock(); defer { writerLock.unlock() }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("tp_v6_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: tempURL)
        recordingOutputURL = tempURL
        
        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else {
            statusMessage = "无法初始化录像器"; return
        }
        let bitrate = (tier == .eco720p30) ? 4_500_000 : (tier == .pro1080p60 ? 12_000_000 : 8_000_000)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: tier.width,
            AVVideoHeightKey: tier.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: tier.width,
                kCVPixelBufferHeightKey as String: tier.height
            ]
        )
        
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128000
        ])
        aInput.expectsMediaDataInRealTime = true
        
        if writer.canAdd(vInput) { writer.add(vInput) }
        if writer.canAdd(aInput) { writer.add(aInput) }
        
        self.assetWriter = writer; self.videoWriterInput = vInput; self.pixelBufferAdaptor = adaptor; self.audioWriterInput = aInput
        self.isWritingSessionStarted = false
        writer.startWriting()
        isRecording = true
        statusMessage = "录制中..."
    }
    
    private func stopVideoRecording() {
        writerLock.lock()
        guard let writer = assetWriter else { writerLock.unlock(); return }
        let outputURL = recordingOutputURL
        videoWriterInput?.markAsFinished(); audioWriterInput?.markAsFinished()
        assetWriter = nil; videoWriterInput = nil; pixelBufferAdaptor = nil; audioWriterInput = nil; isWritingSessionStarted = false
        writerLock.unlock()
        
        writer.finishWriting { [weak self] in
            guard let url = outputURL, writer.status == .completed else {
                DispatchQueue.main.async { self?.statusMessage = "录像保存失败" }; return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { _, _ in
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { self?.statusMessage = "视频已保存至相册" }
            }
        }
    }
    
    private func startAudioOnlyRecording() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = docs.appendingPathComponent("voice_\(Int(Date().timeIntervalSince1970)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        audioFileLock.lock()
        audioRecordFile = try? AVAudioFile(forWriting: url, settings: settings)
        audioFileLock.unlock()
        isRecording = true
        statusMessage = "变声录音中..."
    }
    
    private func startAutoScroll(pixelsPerSecond: Double) {
        scrollTimer?.invalidate()
        let interval = 0.03
        let step = CGFloat(pixelsPerSecond * interval)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.scrollOffset += step
        }
    }
    
    private func startSpeechRecognition() {
        stopSpeechRecognition()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if speechRecognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        self.recognitionRequest = request
        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let self = self, let result = result else { return }
            self.matchSpokenTextToScript(result.bestTranscription.formattedString)
        }
    }
    
    private func stopSpeechRecognition() {
        recognitionRequest?.endAudio(); recognitionTask?.cancel()
        recognitionRequest = nil; recognitionTask = nil
    }
    
    // VoiceGlide 防抖动：上次推进时间，用于冷却，避免“说几个字就往前跳”
    private var lastAdvanceTime: Date = .distantPast

    /// 去掉空白、标点、符号，只保留实义字符，便于做连续子串匹配
    private func normalizedForMatch(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
    }

    private func matchSpokenTextToScript(_ spokenText: String) {
        let cleaned = normalizedForMatch(spokenText)
        guard cleaned.count >= 3 else { return }
        let lines = scriptLines
        guard !lines.isEmpty, currentLineIndex < lines.count - 1 else { return }

        // 冷却：SFSpeechRecognition 的部分结果每 0.1~0.3 秒回来一次，
        // 不设冷却会连续命中、越跳越快，表现为“滚动过快不跟读”
        let now = Date()
        guard now.timeIntervalSince(lastAdvanceTime) >= 0.9 else { return }

        // 只考察当前行之后的 1~2 行，绝不跨行乱跳
        let tail = String(cleaned.suffix(10))
        let searchEnd = min(currentLineIndex + 2, lines.count - 1)
        guard currentLineIndex + 1 <= searchEnd else { return }

        var bestIndex: Int?
        var bestLength = 0

        for index in (currentLineIndex + 1)...searchEnd {
            let line = normalizedForMatch(lines[index])
            guard line.count >= 3 else { continue }
            let maxProbe = min(8, tail.count, line.count)
            guard maxProbe >= 3 else { continue }
            // 从最长后缀开始退，要求“连续出现”，而不是零散字面命中
            for length in stride(from: maxProbe, through: 3, by: -1) {
                let probe = String(tail.suffix(length))
                if line.contains(probe) {
                    if length > bestLength {
                        bestLength = length
                        bestIndex = index
                    }
                    break
                }
            }
        }

        guard let target = bestIndex, bestLength >= 3 else { return }

        // 一次最多推进一行；要跳两行必须有连续 6 字以上的强证据
        if target > currentLineIndex + 1 && bestLength < 6 { return }

        lastAdvanceTime = now
        DispatchQueue.main.async { self.currentLineIndex = min(target, lines.count - 1) }
    }
    
    private func updatePerformanceStats() {
        fpsFrameCount += 1
        let now = Date()
        let elapsed = now.timeIntervalSince(lastFPSTick)
        if elapsed >= 1.0 {
            let fps = Int(Double(fpsFrameCount) / elapsed)
            fpsFrameCount = 0
            lastFPSTick = now
            let thermalText: String
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: thermalText = "低温"
            case .fair: thermalText = "微温"
            case .serious: thermalText = "较热·降频保护"
            case .critical: thermalText = "过热"
            @unknown default: thermalText = "正常"
            }
            DispatchQueue.main.async {
                self.currentFPS = fps
                self.thermalLabel = thermalText
            }
        }
    }
}

// MARK: - 视频流处理代理（美颜 + 换脸 -> Metal 预览 + 录像 + 直播推流）
extension TeleprompterEngine: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let rawPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        
        updatePerformanceStats()
        
        let (processedCIImage, processedPixelBuffer) = beautyEngine.process(
            pixelBuffer: rawPixelBuffer,
            beauty: currentBeautySettings,
            faceSwap: currentFaceSwapSettings
        )
        
        metalPreviewView?.update(image: processedCIImage)
        
        writerLock.lock()
        if let writer = assetWriter, writer.status == .writing, let vInput = videoWriterInput, let adaptor = pixelBufferAdaptor {
            if !isWritingSessionStarted { writer.startSession(atSourceTime: pts); isWritingSessionStarted = true }
            if vInput.isReadyForMoreMediaData { adaptor.append(processedPixelBuffer, withPresentationTime: pts) }
        }
        writerLock.unlock()
        
        if isLiveStreaming {
            rtmpStreamer.appendVideoPixelBuffer(processedPixelBuffer, presentationTime: pts)
        }
    }
}
