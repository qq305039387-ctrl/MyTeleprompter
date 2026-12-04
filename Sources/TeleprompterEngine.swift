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
    
    @Published var currentFPS: Int = 0
    @Published var thermalLabel: String = "低温"
    @Published var hasLoadedFacePhoto: Bool = false
    @Published var facePhotoStatus: String = "尚未选择照片"
    
    /// 自动将长段落按标点与固定字数（每行约 12~14 字）拆分为单行，确保语音跟随逐行推进而不是整段跳过去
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
                // 遇到标点且当前行已有 6 字以上，或达到单行上限 14 字，立即换行
                if (isPunct && current.count >= 6) || current.count >= maxLineChars {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { result.append(trimmed) }
                    current = ""
                }
            }
            let remainder = current.trimmingCharacters(in: .whitespaces)
            if !remainder.isEmpty {
                // 如果末尾剩余太短（<=3字）且上一行不太长，合并到上一行避免孤字
                if remainder.count <= 3, let last = result.last, last.count + remainder.count <= maxLineChars + 2 {
                    result[result.count - 1] = last + remainder
                } else {
                    result.append(remainder)
                }
            }
        }
        return result
    }
    
    let beautyEngine = BeautyFilterEngine()
    let voiceEngine = VoiceChangerEngine()
    weak var metalPreviewView: MetalPreviewView?
    
    var currentFaceSwapSettings: FaceSwapSettings = FaceSwapSettings()
    var currentPerformanceTier: PerformanceTier = .balanced1080p30
    
    let captureSession = AVCaptureSession()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.teleprompter.sessionQueue")
    private let videoProcessQueue = DispatchQueue(label: "com.teleprompter.videoQueue", qos: .userInteractive)
    private let rtmpStreamer = RTMPStreamer()
    
    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioWriterInput: AVAssetWriterInput?
    private var isWritingSessionStarted = false
    private var recordingOutputURL: URL?
    private let writerLock = NSLock()
    
    private var audioRecordFile: AVAudioFile?
    private let audioFileLock = NSLock()
    
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var lastLineAdvanceTime: Date = .distantPast
    private var lastMatchedSpokenCount: Int = 0
    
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
        
        voiceEngine.onMicLevel = { [weak self] level in self?.micLevel = level }
        voiceEngine.onRawBuffer = { [weak self] rawBuf in self?.recognitionRequest?.append(rawBuf) }
        voiceEngine.onProcessedBuffer = { [weak self] processedBuf, sampleBuffer in
            guard let self = self else { return }
            let pts = CMClockGetTime(CMClockGetHostTimeClock())
            if let sb = sampleBuffer {
                self.writerLock.lock()
                if let writer = self.assetWriter, writer.status == .writing, self.isWritingSessionStarted,
                   let aInput = self.audioWriterInput, aInput.isReadyForMoreMediaData {
                    aInput.append(sb)
                }
                self.writerLock.unlock()
            }
            self.audioFileLock.lock()
            if let file = self.audioRecordFile { try? file.write(from: processedBuf) }
            self.audioFileLock.unlock()
            if self.isLiveStreaming { self.rtmpStreamer.appendProcessedAudioBuffer(processedBuf, presentationTime: pts) }
        }
        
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
    
    func startStudioIO(settings: PromptSettings) {
        self.currentSettings = settings
        self.currentFaceSwapSettings = settings.faceSwap
        self.currentPerformanceTier = settings.performanceTier
        
        if settings.studioMode == .video || settings.studioMode == .live {
            startCamera(front: settings.isFrontCamera, tier: settings.performanceTier)
        } else {
            stopCamera()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.voiceEngine.start(settings: settings.voiceChanger)
        }
    }
    
    func stopStudioIO() {
        stopAll()
        stopCamera()
        voiceEngine.stop()
    }
    
    func startCamera(front: Bool, tier: PerformanceTier) {
        self.isFrontCamera = front; self.currentPerformanceTier = tier
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { DispatchQueue.main.async { self.statusMessage = "未获得相机权限" }; return }
            self.sessionQueue.async {
                self.configureCaptureSession(front: front, tier: tier)
                if !self.captureSession.isRunning { self.captureSession.startRunning() }
            }
        }
    }
    
    func stopCamera() {
        sessionQueue.async { if self.captureSession.isRunning { self.captureSession.stopRunning() } }
    }
    
    private func configureCaptureSession(front: Bool, tier: PerformanceTier) {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = (tier == .eco720p30) ? .hd1280x720 : .hd1920x1080
        for input in captureSession.inputs { captureSession.removeInput(input) }
        
        let position: AVCaptureDevice.Position = front ? .front : .back
        if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            if let videoInput = try? AVCaptureDeviceInput(device: videoDevice), captureSession.canAddInput(videoInput) {
                captureSession.addInput(videoInput)
            }
            try? videoDevice.lockForConfiguration()
            let desired = Double(tier.targetFPS)
            if videoDevice.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= desired && desired <= $0.maxFrameRate }) {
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
    }
    
    func flipCamera() {
        guard !isRecording else { statusMessage = "录制中无法切换镜头"; return }
        isFrontCamera.toggle()
        sessionQueue.async {
            self.configureCaptureSession(front: self.isFrontCamera, tier: self.currentPerformanceTier)
            DispatchQueue.main.async { self.statusMessage = self.isFrontCamera ? "前置镜头" : "后置镜头" }
        }
    }
    
    func loadSwapFacePhoto(_ image: UIImage) {
        facePhotoStatus = "正在识别人脸..."
        beautyEngine.loadSourceFace(from: image) { [weak self] ok, msg in
            self?.hasLoadedFacePhoto = ok; self?.facePhotoStatus = msg; self?.statusMessage = msg
        }
    }
    
    func toggleScrolling(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling { stopScrollingOnly() } else { startScrollingOnly(settings: settings) }
    }
    
    func startScrollingOnly(settings: PromptSettings) {
        self.currentSettings = settings; isScrolling = true
        switch settings.scrollMode {
        case .voice: startSpeechRecognition()
        case .fixedSpeed: startAutoScroll(pixelsPerSecond: settings.fixedSpeed)
        case .wpm: startAutoScroll(pixelsPerSecond: max(12.0, (settings.wordsPerMinute / 60.0) * (settings.fontSize * 0.16)))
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
    
    // MARK: - 主按钮：单段直录 / 停止并保存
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
    
    private func startVideoRecording(tier: PerformanceTier) {
        writerLock.lock(); defer { writerLock.unlock() }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("tp_v9_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: tempURL); recordingOutputURL = tempURL
        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else { statusMessage = "无法初始化录像器"; return }
        let bitrate = (tier == .eco720p30) ? 4_500_000 : (tier == .pro1080p60 ? 12_000_000 : 8_000_000)
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: tier.width, AVVideoHeightKey: tier.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]
        ])
        vInput.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: tier.width, kCVPixelBufferHeightKey as String: tier.height
        ])
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128000
        ])
        aInput.expectsMediaDataInRealTime = true
        if writer.canAdd(vInput) { writer.add(vInput) }
        if writer.canAdd(aInput) { writer.add(aInput) }
        self.assetWriter = writer; self.videoWriterInput = vInput; self.pixelBufferAdaptor = adaptor; self.audioWriterInput = aInput
        self.isWritingSessionStarted = false
        writer.startWriting(); isRecording = true; statusMessage = "录制中..."
    }
    
    private func stopVideoRecording() {
        writerLock.lock()
        guard let writer = assetWriter else { writerLock.unlock(); return }
        let outputURL = recordingOutputURL
        videoWriterInput?.markAsFinished(); audioWriterInput?.markAsFinished()
        assetWriter = nil; videoWriterInput = nil; pixelBufferAdaptor = nil; audioWriterInput = nil; isWritingSessionStarted = false
        writerLock.unlock()
        writer.finishWriting { [weak self] in
            guard let url = outputURL, writer.status == .completed else { DispatchQueue.main.async { self?.statusMessage = "保存失败" }; return }
            PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }) { _, _ in
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { self?.statusMessage = "已保存至相册" }
            }
        }
    }
    
    func stopAll() {
        countdownTimer?.invalidate(); countdownTimer = nil; countdownValue = 0
        stopScrollingOnly()
        if isRecording {
            audioFileLock.lock(); let wasAudio = (audioRecordFile != nil); audioRecordFile = nil; audioFileLock.unlock()
            if wasAudio { statusMessage = "录音已保存" } else { stopVideoRecording() }
            isRecording = false
        }
        if isLiveStreaming || liveState == .connecting { rtmpStreamer.stop(); statusMessage = "直播已结束" }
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
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = docs.appendingPathComponent("voice_\(Int(Date().timeIntervalSince1970)).m4a")
        audioFileLock.lock()
        audioRecordFile = try? AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
        audioFileLock.unlock()
        isRecording = true; statusMessage = "录音中..."
    }
    
    private func startAutoScroll(pixelsPerSecond: Double) {
        scrollTimer?.invalidate()
        let step = CGFloat(pixelsPerSecond * 0.03)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in self?.scrollOffset += step }
    }
    
    // MARK: - VoiceGlide 严格逐行跟随（每次只推进 1 行，绝不整段跳过）
    private func startSpeechRecognition() {
        stopSpeechRecognition()
        lastLineAdvanceTime = .distantPast; lastMatchedSpokenCount = 0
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
    
    private func matchSpokenTextToScript(_ spokenText: String) {
        let cleanSpoken = normalizeForMatch(spokenText)
        // 至少新说出 2 个字，且距上次换行满 0.55 秒冷却期
        guard cleanSpoken.count >= lastMatchedSpokenCount + 2 else { return }
        guard Date().timeIntervalSince(lastLineAdvanceTime) >= 0.55 else { return }
        
        let lines = scriptLines
        guard currentLineIndex < lines.count - 1 else { return }
        
        let recentTail = String(cleanSpoken.suffix(7))
        let currentLine = normalizeForMatch(lines[currentLineIndex])
        let nextIndex = currentLineIndex + 1
        let nextLine = normalizeForMatch(lines[nextIndex])
        
        var shouldAdvanceOneLine = false
        
        // 判定 A：读到当前行结尾（最后 4 个字内连续命中 2~3 字）
        if currentLine.count >= 3 {
            let tailLen = min(currentLine.count, max(3, Int(Double(currentLine.count) * 0.45)))
            let minMatch = currentLine.count <= 4 ? 2 : 3
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: String(currentLine.suffix(tailLen)), minChars: minMatch) {
                shouldAdvanceOneLine = true
            }
        }
        
        // 判定 B：已开口读下一行前半句
        if !shouldAdvanceOneLine && !nextLine.isEmpty {
            let headLen = min(nextLine.count, 8)
            let reqLen = nextLine.count <= 3 ? max(2, nextLine.count) : 3
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: String(nextLine.prefix(headLen)), minChars: reqLen) {
                shouldAdvanceOneLine = true
            }
        }
        
        // 严格每次只往下走 1 行，禁止跨行跳段
        if shouldAdvanceOneLine {
            lastLineAdvanceTime = Date()
            lastMatchedSpokenCount = cleanSpoken.count
            DispatchQueue.main.async {
                self.currentLineIndex = nextIndex
            }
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
    
    private func updatePerformanceStats() {
        fpsFrameCount += 1
        let now = Date(); let elapsed = now.timeIntervalSince(lastFPSTick)
        if elapsed >= 1.0 {
            let fps = Int(Double(fpsFrameCount) / elapsed); fpsFrameCount = 0; lastFPSTick = now
            let thermalText: String
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: thermalText = "低温"; case .fair: thermalText = "微温"
            case .serious: thermalText = "较热"; case .critical: thermalText = "过热"
            @unknown default: thermalText = "正常"
            }
            DispatchQueue.main.async { self.currentFPS = fps; self.thermalLabel = thermalText }
        }
    }
}

extension TeleprompterEngine: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let rawPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        updatePerformanceStats()
        
        let (processedCIImage, processedPixelBuffer) = beautyEngine.process(
            pixelBuffer: rawPixelBuffer, faceSwap: currentFaceSwapSettings
        )
        metalPreviewView?.update(image: processedCIImage)
        
        writerLock.lock()
        if let writer = assetWriter, writer.status == .writing, let vInput = videoWriterInput, let adaptor = pixelBufferAdaptor {
            if !isWritingSessionStarted { writer.startSession(atSourceTime: pts); isWritingSessionStarted = true }
            if vInput.isReadyForMoreMediaData { adaptor.append(processedPixelBuffer, withPresentationTime: pts) }
        }
        writerLock.unlock()
        
        if isLiveStreaming { rtmpStreamer.appendVideoPixelBuffer(processedPixelBuffer, presentationTime: pts) }
    }
}
