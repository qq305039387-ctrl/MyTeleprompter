import AVFoundation
import Speech
import Photos
import Combine
import UIKit

class TeleprompterEngine: NSObject, ObservableObject {
    // MARK: - 状态属性
    @Published var scriptText: String = ""
    @Published var currentLineIndex: Int = 0
    @Published var scrollOffset: CGFloat = 0
    @Published var isRunning: Bool = false        // 正在录制或正在纯提词滚动
    @Published var isRecording: Bool = false      // 正在录制视频
    @Published var countdownValue: Int = 0        // 可视倒计时（>0 时显示）
    @Published var statusMessage: String = "就绪"
    @Published var isFrontCamera: Bool = true
    
    var scriptLines: [String] {
        scriptText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    
    // MARK: - 相机组件
    let captureSession = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.teleprompter.sessionQueue")
    private var isSessionConfigured = false
    
    // MARK: - 语音识别组件
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var usingAudioEngine = false
    
    // MARK: - 定时器（倒计时 & 自动滚动）
    private var countdownTimer: Timer?
    private var scrollTimer: Timer?
    
    override init() {
        super.init()
        SFSpeechRecognizer.requestAuthorization { _ in }
    }
    
    // MARK: - 启动/停止相机
    func startCamera(front: Bool) {
        self.isFrontCamera = front
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.statusMessage = "未获得相机权限" }
                return
            }
            self.sessionQueue.async {
                if !self.isSessionConfigured {
                    self.configureCaptureSession(front: front)
                }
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
    
    private func configureCaptureSession(front: Bool) {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1920x1080
        
        // 移除旧输入
        for input in captureSession.inputs {
            captureSession.removeInput(input)
        }
        
        // 添加摄像头
        let position: AVCaptureDevice.Position = front ? .front : .back
        if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
           let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
           captureSession.canAddInput(videoInput) {
            captureSession.addInput(videoInput)
        }
        
        // 添加麦克风
        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           captureSession.canAddInput(audioInput) {
            captureSession.addInput(audioInput)
        }
        
        // 视频输出
        if !captureSession.outputs.contains(movieOutput), captureSession.canAddOutput(movieOutput) {
            captureSession.addOutput(movieOutput)
        }
        
        // 音频流输出（用于录像时同步喂给语音识别）
        if !captureSession.outputs.contains(audioDataOutput) {
            audioDataOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "com.teleprompter.audioQueue"))
            if captureSession.canAddOutput(audioDataOutput) {
                captureSession.addOutput(audioDataOutput)
            }
        }
        
        captureSession.commitConfiguration()
        isSessionConfigured = true
    }
    
    // MARK: - 前后摄像头反转
    func flipCamera() {
        guard !isRecording else {
            statusMessage = "录像中无法切换镜头"
            return
        }
        isFrontCamera.toggle()
        sessionQueue.async {
            self.configureCaptureSession(front: self.isFrontCamera)
            DispatchQueue.main.async {
                self.statusMessage = self.isFrontCamera ? "已切换至前置镜头" : "已切换至后置镜头"
            }
        }
    }
    
    // MARK: - 开始/停止（带可视倒计时）
    func toggleStartStop(settings: PromptSettings) {
        if isRunning || countdownValue > 0 {
            stopAll()
        } else {
            if settings.countdownSeconds > 0 {
                startCountdown(seconds: settings.countdownSeconds) { [weak self] in
                    self?.beginSession(settings: settings)
                }
            } else {
                beginSession(settings: settings)
            }
        }
    }
    
    private func startCountdown(seconds: Int, completion: @escaping () -> Void) {
        countdownValue = seconds
        statusMessage = "准备开始..."
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else { return }
            if self.countdownValue > 1 {
                self.countdownValue -= 1
            } else {
                timer.invalidate()
                self.countdownValue = 0
                completion()
            }
        }
    }
    
    private func beginSession(settings: PromptSettings) {
        isRunning = true
        
        // 1. 如果是录像模式，开始录制视频
        if settings.isCameraMode {
            startVideoRecording()
        } else {
            statusMessage = "纯提词滚动中..."
        }
        
        // 2. 启动对应的滚动模式
        switch settings.scrollMode {
        case .voice:
            startSpeechRecognition(useStandaloneAudioEngine: !settings.isCameraMode)
        case .fixedSpeed:
            startAutoScroll(pixelsPerSecond: settings.fixedSpeed)
        case .wpm:
            // 根据每分钟字数与当前字号估算滚动像素速度（约每行12~16字）
            let charsPerSecond = settings.wordsPerMinute / 60.0
            let estimatedPixelsPerSecond = max(12.0, charsPerSecond * (settings.fontSize * 0.16))
            startAutoScroll(pixelsPerSecond: estimatedPixelsPerSecond)
        }
    }
    
    func stopAll() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownValue = 0
        
        scrollTimer?.invalidate()
        scrollTimer = nil
        
        stopSpeechRecognition()
        
        if isRecording {
            movieOutput.stopRecording()
            isRecording = false
            statusMessage = "视频已保存至相册"
        } else {
            statusMessage = "已暂停"
        }
        isRunning = false
    }
    
    func resetProgress() {
        currentLineIndex = 0
        scrollOffset = 0
        statusMessage = "已回到开头"
    }
    
    // MARK: - 视频录制
    private func startVideoRecording() {
        if let connection = movieOutput.connection(with: .video), connection.isVideoOrientationSupported {
            let orientation = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.interfaceOrientation ?? .portrait
            switch orientation {
            case .portrait: connection.videoOrientation = .portrait
            case .landscapeLeft: connection.videoOrientation = .landscapeLeft
            case .landscapeRight: connection.videoOrientation = .landscapeRight
            default: break
            }
        }
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("teleprompter_\(Date().timeIntervalSince1970).mov")
        movieOutput.startRecording(to: tempURL, recordingDelegate: self)
        isRecording = true
        statusMessage = "录制中..."
    }
    
    // MARK: - 固定速度 / WPM 平滑滚动
    private func startAutoScroll(pixelsPerSecond: Double) {
        scrollTimer?.invalidate()
        let interval = 0.03
        let step = CGFloat(pixelsPerSecond * interval)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.scrollOffset += step
        }
    }
    
    // MARK: - 离线语音识别与滑动窗口匹配
    private func startSpeechRecognition(useStandaloneAudioEngine: Bool) {
        stopSpeechRecognition()
        
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if speechRecognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request
        
        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let self = self, let result = result else { return }
            let spokenText = result.bestTranscription.formattedString
            self.matchSpokenTextToScript(spokenText)
        }
        
        // 纯提词模式下不开启相机，改用 AVAudioEngine 采集麦克风
        if useStandaloneAudioEngine {
            usingAudioEngine = true
            let audioSession = AVAudioSession.sharedInstance()
            try? audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try? audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.recognitionRequest?.append(buffer)
            }
            audioEngine.prepare()
            try? audioEngine.start()
        } else {
            usingAudioEngine = false
        }
    }
    
    private func stopSpeechRecognition() {
        if usingAudioEngine {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
            usingAudioEngine = false
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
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
                DispatchQueue.main.async {
                    self.currentLineIndex = index
                }
                break
            }
        }
    }
}

// MARK: - 音频流分流代理（录像模式下使用）
extension TeleprompterEngine: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if !usingAudioEngine {
            recognitionRequest?.appendAudioSampleBuffer(sampleBuffer)
        }
    }
}

// MARK: - 视频保存代理
extension TeleprompterEngine: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        guard error == nil else { return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outputFileURL)
        }) { _, _ in
            try? FileManager.default.removeItem(at: outputFileURL)
        }
    }
}
