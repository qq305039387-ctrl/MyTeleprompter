import AVFoundation
import Speech
import Photos
import Combine
import UIKit

struct VideoSegment: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let duration: TimeInterval
}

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
    
    // v8.0 分段拍摄状态
    @Published var recordedSegments: [VideoSegment] = []
    @Published var currentSegmentDuration: TimeInterval = 0
    @Published var isMergingSegments: Bool = false
    
    var totalRecordedDuration: TimeInterval {
        recordedSegments.reduce(0) { $0 + $1.duration } + currentSegmentDuration
    }
    
    @Published var countdownValue: Int = 0
    @Published var micLevel: Float = 0.0
    @Published var statusMessage: String = "就绪"
    @Published var isFrontCamera: Bool = true
    /// 相册写入失败时生成的视频，界面用它弹出系统分享面板（可再存到相册/文件）
    @Published var shareableVideoURL: URL? = nil

    /// 备用保存（UISaveVideoAtPathToSavedPhotosAlbum）的回调
    private var pendingFallbackSaveCompletion: ((Bool) -> Void)?
    private var lastRecordingIssue: String = ""
    
    @Published var currentFPS: Int = 0
    @Published var thermalLabel: String = "低温"
    @Published var hasLoadedFacePhoto: Bool = false
    @Published var facePhotoStatus: String = "尚未选择照片"
    
    /// 提词显示行：先按换行切分，再把长段落切成「一口气能读完」的短句。
    /// 这样语音跟随才会一行一行走，而不是整段跳。
    var scriptLines: [String] {
        var result: [String] = []
        for raw in scriptText.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            result.append(contentsOf: Self.splitForReading(line))
        }
        return result
    }

    /// 把一段文字切成不超过 maxLength 个字的短句，优先在标点处断开
    static func splitForReading(_ text: String, maxLength: Int = 16) -> [String] {
        let breakChars: Set<Character> = ["。", "！", "？", "；", "，", "、", "：", ".", "!", "?", ";", ",", ":", "…"]
        var chunks: [String] = []
        var current = ""
        for ch in text {
            if ch == "\n" || ch == "\r" { continue }
            current.append(ch)
            let hitBreak = breakChars.contains(ch)
            if current.count >= maxLength || (hitBreak && current.count >= 6) {
                let piece = current.trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { chunks.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { chunks.append(tail) }
        return chunks
    }
    
    let beautyEngine = BeautyFilterEngine()
    let voiceEngine = VoiceChangerEngine()
    weak var metalPreviewView: MetalPreviewView?
    
    var currentBeautySettings: BeautySettings = BeautySettings()
    var currentFaceSwapSettings: FaceSwapSettings = FaceSwapSettings()
    var currentPerformanceTier: PerformanceTier = .balanced1080p30
    var currentBackLens: BackLens = .auto
    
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
    private var currentSegmentURL: URL?
    private var segmentStartTime: Date?
    private var segmentTickTimer: Timer?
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
        // 美颜已移除：强制归零，保证相机画面为原始画质（不再磨皮/提亮）
        var noBeauty = BeautySettings()
        noBeauty.smooth = 0; noBeauty.whiten = 0; noBeauty.rosy = 0
        noBeauty.sharpen = 0; noBeauty.slimFace = 0; noBeauty.bigEyes = 0
        self.currentBeautySettings = noBeauty
        self.currentFaceSwapSettings = settings.faceSwap
        self.currentPerformanceTier = settings.performanceTier
        self.currentBackLens = settings.backLens ?? .auto
        
        if settings.studioMode == .video || settings.studioMode == .live {
            startCamera(front: settings.isFrontCamera, tier: settings.performanceTier)
        } else {
            stopCamera()
        }
        // 延迟 0.25 秒启动音频引擎，避免与相机首次授权弹窗并发抢占 AVAudioSession
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.voiceEngine.start(settings: settings.voiceChanger)
        }
    }
    
    func stopStudioIO() {
        stopAll()
        cleanupAllSegmentFiles()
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
        var videoDevice: AVCaptureDevice?
        if front {
            videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        } else {
            // 后置：按用户选择的镜头挑设备，取不到就回退广角
            let wantedType: AVCaptureDevice.DeviceType
            switch currentBackLens {
            case .ultraWide: wantedType = .builtInUltraWideCamera
            case .telephoto: wantedType = .builtInTelephotoCamera
            case .wide, .auto: wantedType = .builtInWideAngleCamera
            }
            videoDevice = AVCaptureDevice.default(wantedType, for: .video, position: .back)
            if videoDevice == nil {
                videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                if currentBackLens != .auto && currentBackLens != .wide {
                    DispatchQueue.main.async { self.statusMessage = "该镜头不可用，已用广角" }
                }
            }
        }
        if let videoDevice = videoDevice {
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
        guard !isRecording else { statusMessage = "请先暂停再翻转镜头"; return }
        isFrontCamera.toggle()
        sessionQueue.async {
            self.configureCaptureSession(front: self.isFrontCamera, tier: self.currentPerformanceTier)
            DispatchQueue.main.async { self.statusMessage = self.isFrontCamera ? "前置镜头" : "后置镜头" }
        }
    }

    /// 切换后置镜头（0.5×/1×/长焦）
    func setBackLens(_ lens: BackLens) {
        guard !isRecording else { statusMessage = "请先暂停再切换镜头"; return }
        guard !isFrontCamera else { statusMessage = "镜头选择仅后置可用"; return }
        currentBackLens = lens
        sessionQueue.async {
            self.configureCaptureSession(front: false, tier: self.currentPerformanceTier)
            DispatchQueue.main.async { self.statusMessage = "后置镜头 \(lens.label)" }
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
    
    // MARK: - 主按钮：录像模式支持分段暂停/继续；其他模式保持原逻辑
    func triggerPrimaryAction(settings: PromptSettings) {
        self.currentSettings = settings
        if countdownValue > 0 {
            countdownTimer?.invalidate(); countdownTimer = nil; countdownValue = 0; return
        }
        
        if settings.studioMode == .video {
            if isRecording {
                // 连续拍摄：再次点击 = 停止并保存到相册
                stopContinuousAndSave()
            } else if settings.countdownSeconds > 0 {
                startCountdown(seconds: settings.countdownSeconds) { [weak self] in
                    self?.startNewVideoSegment(tier: settings.performanceTier)
                    self?.startScrollingOnly(settings: settings)
                }
            } else {
                startNewVideoSegment(tier: settings.performanceTier)
                startScrollingOnly(settings: settings)
            }
            return
        }
        
        if isRecording || isLiveStreaming || (settings.studioMode == .teleprompter && isScrolling) {
            stopAll(); return
        }
        if settings.countdownSeconds > 0 {
            startCountdown(seconds: settings.countdownSeconds) { [weak self] in self?.beginOtherMode(settings: settings) }
        } else { beginOtherMode(settings: settings) }
    }
    
    private func beginOtherMode(settings: PromptSettings) {
        switch settings.studioMode {
        case .video: break
        case .teleprompter: startScrollingOnly(settings: settings); statusMessage = "提词滚动中"
        case .audio: startAudioOnlyRecording(); startScrollingOnly(settings: settings)
        case .live:
            let cfg = settings.config(for: settings.selectedLivePlatform)
            let w: Int32 = settings.liveResolution720p ? 720 : 1080
            let h: Int32 = settings.liveResolution720p ? 1280 : 1920
            rtmpStreamer.start(serverURL: cfg.serverURL, streamKey: cfg.streamKey, width: w, height: h, bitrateKbps: settings.liveBitrateKbps)
            startScrollingOnly(settings: settings)
        }
    }
    
    // MARK: - 分段拍摄核心控制（开始新段 / 暂停当前段 / 撤回上一段 / 一键重拍 / 合成保存）
    private func startNewVideoSegment(tier: PerformanceTier) {
        writerLock.lock(); defer { writerLock.unlock() }
        let segURL = FileManager.default.temporaryDirectory.appendingPathComponent("seg_\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: segURL)
        currentSegmentURL = segURL
        
        guard let writer = try? AVAssetWriter(outputURL: segURL, fileType: .mp4) else {
            DispatchQueue.main.async { self.statusMessage = "无法初始化录像器" }
            return
        }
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
        writer.startWriting()
        
        segmentStartTime = Date()
        DispatchQueue.main.async {
            self.isRecording = true
            self.currentSegmentDuration = 0
            self.statusMessage = "录制中，再次点击停止并保存"
            self.segmentTickTimer?.invalidate()
            self.segmentTickTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self, let start = self.segmentStartTime else { return }
                self.currentSegmentDuration = Date().timeIntervalSince(start)
            }
        }
    }
    
    func pauseCurrentVideoSegment(completion: (() -> Void)? = nil) {
        stopScrollingOnly()
        segmentTickTimer?.invalidate(); segmentTickTimer = nil
        
        writerLock.lock()
        guard let writer = assetWriter else {
            writerLock.unlock()
            DispatchQueue.main.async { self.isRecording = false; self.currentSegmentDuration = 0; completion?() }
            return
        }
        let segURL = currentSegmentURL
        let duration = max(0.2, Date().timeIntervalSince(segmentStartTime ?? Date()))
        videoWriterInput?.markAsFinished(); audioWriterInput?.markAsFinished()
        assetWriter = nil; videoWriterInput = nil; pixelBufferAdaptor = nil; audioWriterInput = nil
        isWritingSessionStarted = false; currentSegmentURL = nil; segmentStartTime = nil
        writerLock.unlock()
        
        DispatchQueue.main.async { self.isRecording = false; self.currentSegmentDuration = 0 }
        
        writer.finishWriting { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { completion?(); return }
                // 只要文件真的落盘就收下这一段。原来只认 writer.status == .completed，
                // 一旦状态异常这一段就被丢掉，导致「继续录 / 完成」永远不出现。
                if let url = segURL,
                   FileManager.default.fileExists(atPath: url.path),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? Int, size > 1024 {
                    var finalDuration = duration
                    let assetSeconds = AVURLAsset(url: url).duration.seconds
                    if assetSeconds.isFinite, assetSeconds > 0.05 { finalDuration = assetSeconds }
                    self.recordedSegments.append(VideoSegment(url: url, duration: finalDuration))
                    self.statusMessage = "已暂停（共 \(self.recordedSegments.count) 段），可继续录或点完成保存"
                } else {
                    self.statusMessage = "分段保存异常，请重拍"
                }
                completion?()
            }
        }
    }
    
    /// 连续拍摄：停止并保存为一个完整视频（分段拍摄已移除）
    func stopContinuousAndSave() {
        stopScrollingOnly()
        segmentTickTimer?.invalidate(); segmentTickTimer = nil

        writerLock.lock()
        guard let writer = assetWriter else {
            writerLock.unlock()
            DispatchQueue.main.async {
                self.isRecording = false
                self.currentSegmentDuration = 0
                self.statusMessage = "没有正在进行的录制，无法保存"
            }
            return
        }
        let url = currentSegmentURL
        // 先记录写入器状态，finishWriting 之后状态可能变化，失败时用它给用户一个具体原因。
        let writerStatus = writer.status
        let writerError = writer.error?.localizedDescription
        lastRecordingIssue = ""
        if writerStatus != .writing, let issue = writerError {
            lastRecordingIssue = "录制写入异常：\(issue)"
        }
        videoWriterInput?.markAsFinished(); audioWriterInput?.markAsFinished()
        assetWriter = nil; videoWriterInput = nil; pixelBufferAdaptor = nil; audioWriterInput = nil
        isWritingSessionStarted = false; currentSegmentURL = nil; segmentStartTime = nil
        writerLock.unlock()

        DispatchQueue.main.async {
            self.isRecording = false
            self.statusMessage = "正在保存视频..."
        }

        writer.finishWriting { [weak self] in
            guard let self = self else { return }
            guard let url = url, FileManager.default.fileExists(atPath: url.path) else {
                DispatchQueue.main.async {
                    self.currentSegmentDuration = 0
                    self.statusMessage = "录制失败：文件未生成。\(self.lastRecordingIssue)"
                }
                return
            }
            if writer.status != .completed {
                let reason = writer.error?.localizedDescription ?? "状态 \(writer.status.rawValue)"
                if self.lastRecordingIssue.isEmpty { self.lastRecordingIssue = "写入器收尾异常：\(reason)" }
            }
            self.saveVideoToPhotos(url: url) { ok in
                // 只有真正保存成功才删临时文件；失败时 saveVideoToPhotos 会把文件搬到“文件”App 可访问目录。
                if ok { try? FileManager.default.removeItem(at: url) }
                DispatchQueue.main.async { self.currentSegmentDuration = 0 }
            }
        }
    }

    /// 撤回上一段
    func undoLastSegment() {
        guard !isRecording, let last = recordedSegments.popLast() else { return }
        try? FileManager.default.removeItem(at: last.url)
        statusMessage = recordedSegments.isEmpty ? "已撤回，可重新开拍" : "已撤回上一段（剩余 \(recordedSegments.count) 段）"
    }
    
    /// 一键重拍（清空所有分段并重置提词进度）
    func retakeAllSegments() {
        if isRecording {
            pauseCurrentVideoSegment { [weak self] in
                self?.cleanupAllSegmentFiles()
                self?.resetProgress()
                self?.statusMessage = "已清空重拍"
            }
        } else {
            cleanupAllSegmentFiles()
            resetProgress()
            statusMessage = "已清空重拍"
        }
    }
    
    /// 完成并无缝合成所有分段保存到相册
    func finishAndSaveSegments() {
        if isRecording {
            pauseCurrentVideoSegment { [weak self] in
                self?.mergeAndExportSegments()
            }
        } else {
            mergeAndExportSegments()
        }
    }
    
    private func mergeAndExportSegments() {
        guard !recordedSegments.isEmpty else { return }
        isMergingSegments = true
        statusMessage = "正在合成 \(recordedSegments.count) 段视频..."
        let segmentsToMerge = recordedSegments
        
        // 只有 1 段时直接写入相册，零耗时
        if segmentsToMerge.count == 1, let singleURL = segmentsToMerge.first?.url {
            saveVideoToPhotos(url: singleURL, successMessage: "视频已保存至相册") { [weak self] ok in
                DispatchQueue.main.async {
                    self?.isMergingSegments = false
                    if ok { self?.cleanupAllSegmentFiles() }
                }
            }
            return
        }
        
        // 多段使用 AVMutableComposition 无缝拼接
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let composition = AVMutableComposition()
            guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                DispatchQueue.main.async { self?.isMergingSegments = false; self?.statusMessage = "合成初始化失败" }
                return
            }
            
            var insertTime = CMTime.zero
            for seg in segmentsToMerge {
                let asset = AVURLAsset(url: seg.url)
                let duration = asset.duration
                guard duration.seconds > 0.05 else { continue }
                let range = CMTimeRange(start: .zero, duration: duration)
                if let vTrack = asset.tracks(withMediaType: .video).first {
                    try? compVideo.insertTimeRange(range, of: vTrack, at: insertTime)
                }
                if let aTrack = asset.tracks(withMediaType: .audio).first {
                    try? compAudio.insertTimeRange(range, of: aTrack, at: insertTime)
                }
                insertTime = CMTimeAdd(insertTime, duration)
            }
            
            let mergedURL = FileManager.default.temporaryDirectory.appendingPathComponent("merged_\(Int(Date().timeIntervalSince1970)).mp4")
            try? FileManager.default.removeItem(at: mergedURL)
            
            guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
                DispatchQueue.main.async { self?.isMergingSegments = false; self?.statusMessage = "导出器创建失败" }
                return
            }
            exporter.outputURL = mergedURL
            exporter.outputFileType = .mp4
            exporter.shouldOptimizeForNetworkUse = true
            
            exporter.exportAsynchronously {
                if exporter.status == .completed {
                    self?.saveVideoToPhotos(url: mergedURL, successMessage: "分段视频已合成并保存至相册") { ok in
                        if ok { try? FileManager.default.removeItem(at: mergedURL) }
                        DispatchQueue.main.async {
                            self?.isMergingSegments = false
                            if ok { self?.cleanupAllSegmentFiles() }
                        }
                    }
                } else {
                    DispatchQueue.main.async {
                        self?.isMergingSegments = false
                        self?.statusMessage = "视频合成失败"
                    }
                }
            }
        }
    }
    
    /// 保存视频到相册：显式申请相册权限 → 校验文件 → 系统写入 → 失败时备用接口 + 保留文件到“文件”App。
    private func saveVideoToPhotos(url: URL, successMessage: String = "视频已保存到相册", completion: @escaping (Bool) -> Void) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let asset = AVURLAsset(url: url)
        let seconds = asset.duration.seconds
        guard size > 4096, seconds.isFinite, seconds > 0.2, !asset.tracks.isEmpty else {
            let reason = lastRecordingIssue.isEmpty ? "视频文件无效（\(size) 字节 / \(seconds.isFinite ? String(format: "%.1f", seconds) : "?") 秒）" : lastRecordingIssue
            keepVideoForManualSave(url: url, reason: reason)
            completion(false)
            return
        }

        requestPhotoWriteAccess { [weak self] granted in
            guard let self = self else { completion(false); return }
            guard granted else {
                self.keepVideoForManualSave(url: url, reason: "未获得相册写入权限，请在系统设置中允许“仅添加照片”")
                completion(false)
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { saved, error in
                if saved {
                    DispatchQueue.main.async { self.statusMessage = successMessage }
                    completion(true)
                    return
                }

                // 某些系统上 performChanges 会因权限状态/后台状态失败，再走一次系统旧接口。
                let reason = error?.localizedDescription ?? (self.lastRecordingIssue.isEmpty ? "系统未返回原因" : self.lastRecordingIssue)
                DispatchQueue.main.async {
                    self.statusMessage = "正在尝试备用保存方式..."
                    self.pendingFallbackSaveCompletion = { ok in
                        if ok {
                            self.statusMessage = successMessage
                        } else {
                            self.keepVideoForManualSave(url: url, reason: reason)
                        }
                        completion(ok)
                    }
                    UISaveVideoAtPathToSavedPhotosAlbum(url.path, self, #selector(self.video(_:didFinishSavingWithError:contextInfo:)), nil)
                }
            }
        }
    }

    private func requestPhotoWriteAccess(completion: @escaping (Bool) -> Void) {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            completion(true)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                completion(status == .authorized || status == .limited)
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    /// 相册写入失败时把视频留在 App 文档目录，用户可在“文件”App → MyTeleprompter 中取回。
    private func keepVideoForManualSave(url: URL, reason: String) {
        let name = "未保存视频_\(Int(Date().timeIntervalSince1970)).mp4"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        var detail = ""
        var savedURL: URL? = nil
        if let docs = docs {
            let dest = docs.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                savedURL = dest
                detail = "视频已保留，请在弹出的分享面板中选择“存储到文件”或“存储视频”"
            }
        }
        DispatchQueue.main.async {
            self.shareableVideoURL = savedURL
            self.statusMessage = "保存失败：\(reason)。\(detail)"
        }
    }

    @objc private func video(_ videoPath: String, didFinishSavingWithError error: Error?, contextInfo: UnsafeMutableRawPointer?) {
        let done = pendingFallbackSaveCompletion
        pendingFallbackSaveCompletion = nil
        done?(error == nil)
    }
    
    private func cleanupAllSegmentFiles() {
        for seg in recordedSegments { try? FileManager.default.removeItem(at: seg.url) }
        recordedSegments.removeAll()
        currentSegmentDuration = 0
    }
    
    func stopAll() {
        countdownTimer?.invalidate(); countdownTimer = nil; countdownValue = 0
        stopScrollingOnly()
        if isRecording {
            audioFileLock.lock(); let wasAudio = (audioRecordFile != nil); audioRecordFile = nil; audioFileLock.unlock()
            if wasAudio {
                statusMessage = "录音已保存"
                isRecording = false
            } else {
                stopContinuousAndSave()
            }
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
        guard cleanSpoken.count >= lastMatchedSpokenCount + 2 else { return }
        guard Date().timeIntervalSince(lastLineAdvanceTime) >= 0.75 else { return }
        let lines = scriptLines
        guard currentLineIndex < lines.count - 1 else { return }
        
        let recentTail = String(cleanSpoken.suffix(8))
        let currentLine = normalizeForMatch(lines[currentLineIndex])
        let nextIndex = currentLineIndex + 1
        let nextLine = normalizeForMatch(lines[nextIndex])
        var targetIndex: Int? = nil
        
        if currentLine.count >= 4 {
            let tailLen = max(3, Int(Double(currentLine.count) * 0.45))
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: String(currentLine.suffix(tailLen)), minChars: 3) { targetIndex = nextIndex }
        }
        if targetIndex == nil {
            let reqLen = nextLine.count <= 3 ? max(2, nextLine.count) : 3
            if hasContiguousOrPinyinMatch(spoken: recentTail, in: nextLine, minChars: reqLen) { targetIndex = nextIndex }
        }
        let skipIndex = currentLineIndex + 2
        if targetIndex == nil && skipIndex < lines.count {
            let skipLine = normalizeForMatch(lines[skipIndex])
            if skipLine.count >= 4 && hasContiguousMatch(spoken: recentTail, in: skipLine, minLength: 4) { targetIndex = skipIndex }
        }
        if let newIndex = targetIndex {
            lastLineAdvanceTime = Date(); lastMatchedSpokenCount = cleanSpoken.count
            DispatchQueue.main.async { self.currentLineIndex = newIndex }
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
            if subPinyin.count >= 6 && targetPinyin.contains(subPinyin) { return true }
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
            pixelBuffer: rawPixelBuffer, beauty: currentBeautySettings, faceSwap: currentFaceSwapSettings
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
