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
    
    var scriptLines: [String] {
        scriptText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    
    let beautyEngine = BeautyFilterEngine()
    weak var metalPreviewView: MetalPreviewView?
    var currentBeautySettings: BeautySettings = BeautySettings()
    
    let captureSession = AVCaptureSession()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.teleprompter.sessionQueue")
    private let videoProcessQueue = DispatchQueue(label: "com.teleprompter.videoQueue", qos: .userInteractive)
    private var isSessionConfigured = false
    private let rtmpStreamer = RTMPStreamer()
    
    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioWriterInput: AVAssetWriterInput?
    private var isWritingSessionStarted = false
    private var recordingOutputURL: URL?
    private let writerLock = NSLock()
    
    private var audioRecorder: AVAudioRecorder?
    @Published var lastAudioFileURL: URL?
    
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var usingAudioEngine = false
    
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
            case .idle:
                self.isLiveStreaming = false
                self.stopLiveTimer()
            case .connecting:
                self.statusMessage = "正在连接推流服务器..."
            case .live:
                self.isLiveStreaming = true
                self.statusMessage = "美颜直播中"
                self.startLiveTimer()
            case .error(let msg):
                self.isLiveStreaming = false
                self.statusMessage = msg
                self.stopLiveTimer()
            }
        }
        rtmpStreamer.onBitrateUpdate = { [weak self] kbps in
            self?.liveBitrateKbps = kbps
        }
    }
    
    func startCamera(front: Bool) {
        self.isFrontCamera = front
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.statusMessage = "未获得相机权限" }
                return
            }
            self.sessionQueue.async {
                if !self.isSessionConfigured { self.configureCaptureSession(front: front) }
                if !self.captureSession.isRunning { self.captureSession.startRunning() }
            }
        }
    }
    
    func stopCamera() {
        sessionQueue.async {
            if self.captureSession.isRunning { self.captureSession.stopRunning() }
        }
    }
    
    private func configureCaptureSession(front: Bool) {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1280x720
        for input in captureSession.inputs { captureSession.removeInput(input) }
        
        let position: AVCaptureDevice.Position = front ? .front : .back
        if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
           let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
           captureSession.canAddInput(videoInput) {
            captureSession.addInput(videoInput)
        }
        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           captureSession.canAddInput(audioInput) {
            captureSession.addInput(audioInput)
        }
        if !captureSession.outputs.contains(videoDataOutput) {
            videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.setSampleBufferDelegate(self, queue: videoProcessQueue)
            if captureSession.canAddOutput(videoDataOutput) { captureSession.addOutput(videoDataOutput) }
        }
        if !captureSession.outputs.contains(audioDataOutput) {
            audioDataOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "com.teleprompter.audioQueue"))
            if captureSession.canAddOutput(audioDataOutput) { captureSession.addOutput(audioDataOutput) }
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
            self.configureCaptureSession(front: self.isFrontCamera)
            DispatchQueue.main.async {
                self.statusMessage = self.isFrontCamera ? "前置镜头" : "后置镜头"
            }
        }
    }
    
    func toggleScrolling(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling { stopScrollingOnly() } else { startScrollingOnly(settings: settings) }
    }
    
    func startScrollingOnly(settings: PromptSettings) {
        self.currentSettings = settings
        isScrolling = true
        let useCameraAudio = (settings.studioMode == .video || settings.studioMode == .live)
        switch settings.scrollMode {
        case .voice:
            startSpeechRecognition(useStandaloneAudioEngine: !useCameraAudio)
        case .fixedSpeed:
            startAutoScroll(pixelsPerSecond: settings.fixedSpeed)
        case .wpm:
            let cps = settings.wordsPerMinute / 60.0
            let pps = max(12.0, cps * (settings.fontSize * 0.16))
            startAutoScroll(pixelsPerSecond: pps)
        }
    }
    
    func stopScrollingOnly() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        stopSpeechRecognition()
        isScrolling = false
    }
    
    func updateSpeedLive(settings: PromptSettings) {
        self.currentSettings = settings
        if isScrolling && settings.scrollMode != .voice {
            startScrollingOnly(settings: settings)
        }
    }
    
    func triggerPrimaryAction(settings: PromptSettings) {
        self.currentSettings = settings
        if isRecording || isLiveStreaming || countdownValue > 0 || (settings.studioMode == .teleprompter && isScrolling) {
            stopAll()
            return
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
            startBeautifiedVideoRecording()
            startScrollingOnly(settings: settings)
        case .teleprompter:
            startScrollingOnly(settings: settings)
            statusMessage = "提词滚动中"
        case .audio:
            startAudioRecording()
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
            if audioRecorder?.isRecording == true {
                audioRecorder?.stop()
                statusMessage = "录音已保存"
            } else {
                stopBeautifiedVideoRecording()
            }
            isRecording = false
        }
        if isLiveStreaming || liveState == .connecting {
            rtmpStreamer.stop()
            statusMessage = "直播已结束"
        }
    }
    
    func resetProgress() {
        currentLineIndex = 0
        scrollOffset = 0
    }
    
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
    
    private func stopLiveTimer() {
        liveDurationTimer?.invalidate(); liveDurationTimer = nil
    }
    
    private func startBeautifiedVideoRecording() {
        writerLock.lock()
        defer { writerLock.unlock() }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("tp_beauty_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: tempURL)
        recordingOutputURL = tempURL
        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else {
            statusMessage = "无法初始化录像器"; return
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 720, AVVideoHeightKey: 1280,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_500_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 720, kCVPixelBufferHeightKey as String: 1280
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: adaptorAttrs)
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128000
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true
        if writer.canAdd(vInput) { writer.add(vInput) }
        if writer.canAdd(aInput) { writer.add(aInput) }
        self.assetWriter = writer; self.videoWriterInput = vInput; self.pixelBufferAdaptor = adaptor; self.audioWriterInput = aInput
        self.isWritingSessionStarted = false
        writer.startWriting()
        isRecording = true
        statusMessage = "美颜录制中..."
    }
    
    private func stopBeautifiedVideoRecording() {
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
                DispatchQueue.main.async { self?.statusMessage = "美颜视频已保存至相册" }
            }
        }
    }
    
    private func startAudioRecording() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = docs.appendingPathComponent("audio_\(Int(Date().timeIntervalSince1970)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        audioRecorder = try? AVAudioRecorder(url: url, settings: settings)
        audioRecorder?.record()
        lastAudioFileURL = url
        isRecording = true
        statusMessage = "录音中..."
    }
    
    private func startAutoScroll(pixelsPerSecond: Double) {
        scrollTimer?.invalidate()
        let interval = 0.03
        let step = CGFloat(pixelsPerSecond * interval)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.scrollOffset += step
        }
    }
    
    private func startSpeechRecognition(useStandaloneAudioEngine: Bool) {
        stopSpeechRecognition()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if speechRecognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        self.recognitionRequest = request
        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let self = self, let result = result else { return }
            self.matchSpokenTextToScript(result.bestTranscription.formattedString)
        }
        if useStandaloneAudioEngine {
            usingAudioEngine = true
            let audioSession = AVAudioSession.sharedInstance()
            try? audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try? audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.recognitionRequest?.append(buffer)
                self?.updateMicLevel(from: buffer)
            }
            audioEngine.prepare()
            try? audioEngine.start()
        } else {
            usingAudioEngine = false
        }
    }
    
    private func stopSpeechRecognition() {
        if usingAudioEngine {
            audioEngine.stop(); audioEngine.inputNode.removeTap(onBus: 0); usingAudioEngine = false
        }
        recognitionRequest?.endAudio(); recognitionTask?.cancel()
        recognitionRequest = nil; recognitionTask = nil
    }
    
    private func matchSpokenTextToScript(_ spokenText: String) {
        let recentSpoken = String(spokenText.suffix(6))
        guard recentSpoken.count >= 2 else { return }
        let lines = scriptLines
        let searchStart = currentLineIndex
        let searchEnd = min(currentLineIndex + 3, lines.count - 1)
        guard searchStart <= searchEnd else { return }
        for index in searchStart...searchEnd {
            let line = lines[index]
            let matchCount = recentSpoken.filter { line.contains($0) }.count
            if matchCount >= 2 && index > currentLineIndex {
                DispatchQueue.main.async { self.currentLineIndex = index }
                break
            }
        }
    }
    
    private func updateMicLevel(from buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<frameLength { sum += channelData[i] * channelData[i] }
        let normalized = min(1.0, max(0.0, sqrt(sum / Float(frameLength)) * 8.0))
        DispatchQueue.main.async { self.micLevel = normalized }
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
        let normalized = min(1.0, max(0.0, sqrt(sum / Float(max(1, sampled))) * 6.0))
        DispatchQueue.main.async { self.micLevel = normalized }
    }
}

extension TeleprompterEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output == videoDataOutput {
            guard let rawPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let (processedCIImage, processedPixelBuffer) = beautyEngine.process(pixelBuffer: rawPixelBuffer, settings: currentBeautySettings)
            metalPreviewView?.update(image: processedCIImage)
            
            writerLock.lock()
            if let writer = assetWriter, writer.status == .writing, let vInput = videoWriterInput, let adaptor = pixelBufferAdaptor {
                if !isWritingSessionStarted { writer.startSession(atSourceTime: pts); isWritingSessionStarted = true }
                if vInput.isReadyForMoreMediaData { adaptor.append(processedPixelBuffer, withPresentationTime: pts) }
            }
            writerLock.unlock()
            
            if isLiveStreaming { rtmpStreamer.appendVideoPixelBuffer(processedPixelBuffer, presentationTime: pts) }
        } else if output == audioDataOutput {
            updateMicLevel(from: sampleBuffer)
            if !usingAudioEngine { recognitionRequest?.appendAudioSampleBuffer(sampleBuffer) }
            writerLock.lock()
            if let writer = assetWriter, writer.status == .writing, isWritingSessionStarted,
               let aInput = audioWriterInput, aInput.isReadyForMoreMediaData {
                aInput.append(sampleBuffer)
            }
            writerLock.unlock()
            if isLiveStreaming { rtmpStreamer.appendAudioSampleBuffer(sampleBuffer) }
        }
    }
}
