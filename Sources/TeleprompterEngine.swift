import AVFoundation
import Speech
import Photos
import Combine

class TeleprompterEngine: NSObject, ObservableObject {
    // MARK: - 状态属性
    @Published var scriptText: String = """
    大家好，欢迎来到今天的视频。
    这是一段测试提词器的台词。
    当你念到这一句的时候，字幕会自动平滑往上滚动。
    就算中间卡壳或者念错一两个字，系统也能自动跟上你的节奏。
    而且在录像过程中，你可以随时点击编辑修改台词，不会打断录制。
    """
    @Published var currentLineIndex: Int = 0
    @Published var isRecording: Bool = false
    @Published var isVoiceFollowEnabled: Bool = true
    @Published var statusMessage: String = "就绪"
    
    // 将文稿按换行符拆分为句子，方便精准滚动定位
    var scriptLines: [String] {
        scriptText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    
    // MARK: - 相机与录制组件
    let captureSession = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.teleprompter.sessionQueue")
    
    // MARK: - 语音识别组件
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    
    override init() {
        super.init()
        setupPermissionsAndSession()
    }
    
    private func setupPermissionsAndSession() {
        SFSpeechRecognizer.requestAuthorization { _ in }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            if granted { self.configureCaptureSession() }
        }
    }
    
    private func configureCaptureSession() {
        sessionQueue.async {
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .hd1920x1080 // iPhone 12 Pro 可改为 .hd4K3840x2160
            
            // 1. 添加前置摄像头
            if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
               let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
               self.captureSession.canAddInput(videoInput) {
                self.captureSession.addInput(videoInput)
            }
            
            // 2. 添加麦克风
            if let audioDevice = AVCaptureDevice.default(for: .audio),
               let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
               self.captureSession.canAddInput(audioInput) {
                self.captureSession.addInput(audioInput)
            }
            
            // 3. 添加视频文件输出
            if self.captureSession.canAddOutput(self.movieOutput) {
                self.captureSession.addOutput(self.movieOutput)
            }
            
            // 4. 添加音频流输出（用于同步喂给语音识别，避免冲突）
            self.audioDataOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "com.teleprompter.audioQueue"))
            if self.captureSession.canAddOutput(self.audioDataOutput) {
                self.captureSession.addOutput(self.audioDataOutput)
            }
            
            self.captureSession.commitConfiguration()
            self.captureSession.startRunning()
        }
    }
    
    // MARK: - 录制控制
    func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }
    
    private func startRecording() {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("teleprompter_\(Date().timeIntervalSince1970).mov")
        movieOutput.startRecording(to: tempURL, recordingDelegate: self)
        
        DispatchQueue.main.async {
            self.isRecording = true
            self.statusMessage = "录制中..."
        }
        
        if isVoiceFollowEnabled {
            startSpeechRecognition()
        }
    }
    
    private func stopRecording() {
        movieOutput.stopRecording()
        stopSpeechRecognition()
        
        DispatchQueue.main.async {
            self.isRecording = false
            self.statusMessage = "已保存至相册"
        }
    }
    
    // MARK: - 离线语音识别与滑动窗口匹配
    func startSpeechRecognition() {
        stopSpeechRecognition()
        
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // 开启本地离线识别（A14 芯片支持，延迟极低）
        if speechRecognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request
        
        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, error in
            guard let self = self, let result = result else { return }
            let spokenText = result.bestTranscription.formattedString
            self.matchSpokenTextToScript(spokenText)
        }
    }
    
    func stopSpeechRecognition() {
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
    }
    
    /// 滑动窗口匹配：只取刚说出的最后 6 个字，向后搜索 3 行，防止卡壳或误识别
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

// MARK: - 音频流分流代理
extension TeleprompterEngine: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        recognitionRequest?.appendAudioSampleBuffer(sampleBuffer)
    }
}

// MARK: - 视频保存代理
extension TeleprompterEngine: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        guard error == nil else { return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outputFileURL)
        }) { saved, _ in
            try? FileManager.default.removeItem(at: outputFileURL)
        }
    }
}
