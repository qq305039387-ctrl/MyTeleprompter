import Foundation
import AVFoundation
import CoreMedia

/// 防闪退加固版实时音频与变声引擎：
/// - 严格先申请麦克风权限再访问 AVAudioEngine.inputNode（根除进入相机瞬间闪退）
/// - installTap 使用 format: nil 自适应硬件采样率（兼容 iPhone 麦克风与蓝牙耳机）
class VoiceChangerEngine {
    var onRawBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onProcessedBuffer: ((AVAudioPCMBuffer, CMSampleBuffer?) -> Void)?
    var onMicLevel: ((Float) -> Void)?
    
    private let audioEngine = AVAudioEngine()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 3)
    private let timePitchNode = AVAudioUnitTimePitch()
    private let distortionNode = AVAudioUnitDistortion()
    private let reverbNode = AVAudioUnitReverb()
    private let tapMixer = AVAudioMixerNode()
    
    private let audioQueue = DispatchQueue(label: "com.myteleprompter.voiceEngine")
    private var isRunning = false
    private var isNodesAttached = false
    private var currentSettings = VoiceChangerSettings()
    
    init() {
        setupNodes()
    }
    
    private func setupNodes() {
        eqNode.bands[0].filterType = .lowShelf; eqNode.bands[0].frequency = 140; eqNode.bands[0].bypass = false
        eqNode.bands[1].filterType = .parametric; eqNode.bands[1].frequency = 1400; eqNode.bands[1].bandwidth = 1.0; eqNode.bands[1].bypass = false
        eqNode.bands[2].filterType = .highShelf; eqNode.bands[2].frequency = 4800; eqNode.bands[2].bypass = false
        distortionNode.loadFactoryPreset(.speechRadioTower); distortionNode.wetDryMix = 0
        reverbNode.loadFactoryPreset(.mediumHall); reverbNode.wetDryMix = 0
    }
    
    func start(settings: VoiceChangerSettings) {
        self.currentSettings = settings
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard granted, let self = self else { return }
            self.audioQueue.async {
                self.startEngineSafely(settings: settings)
            }
        }
    }
    
    private func startEngineSafely(settings: VoiceChangerSettings) {
        applySettingsInternal(settings)
        guard !isRunning else { return }
        
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            return
        }
        
        if !isNodesAttached {
            audioEngine.attach(eqNode)
            audioEngine.attach(timePitchNode)
            audioEngine.attach(distortionNode)
            audioEngine.attach(reverbNode)
            audioEngine.attach(tapMixer)
            isNodesAttached = true
        }
        
        let inputNode = audioEngine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else { return }
        
        // 统一使用硬件兼容格式连接节点，避免 NSException
        audioEngine.disconnectNodeOutput(inputNode)
        audioEngine.connect(inputNode, to: eqNode, format: hwFormat)
        audioEngine.connect(eqNode, to: timePitchNode, format: hwFormat)
        audioEngine.connect(timePitchNode, to: distortionNode, format: hwFormat)
        audioEngine.connect(distortionNode, to: reverbNode, format: hwFormat)
        audioEngine.connect(reverbNode, to: tapMixer, format: hwFormat)
        audioEngine.connect(tapMixer, to: audioEngine.mainMixerNode, format: hwFormat)
        
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.onRawBuffer?(buffer)
        }
        
        tapMixer.removeTap(onBus: 0)
        tapMixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.computeMicLevel(buffer)
            let pts = CMClockGetTime(CMClockGetHostTimeClock())
            let sb = self.makeCMSampleBuffer(from: buffer, presentationTime: pts)
            self.onProcessedBuffer?(buffer, sb)
        }
        
        audioEngine.mainMixerNode.outputVolume = settings.monitorEarback ? 1.0 : 0.0
        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRunning = true
        } catch {
            isRunning = false
        }
    }
    
    func stop() {
        audioQueue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.audioEngine.inputNode.removeTap(onBus: 0)
            self.tapMixer.removeTap(onBus: 0)
            self.audioEngine.stop()
            self.isRunning = false
        }
    }
    
    func applySettings(_ settings: VoiceChangerSettings) {
        audioQueue.async { [weak self] in
            self?.applySettingsInternal(settings)
        }
    }
    
    private func applySettingsInternal(_ settings: VoiceChangerSettings) {
        self.currentSettings = settings
        if settings.isEnabled {
            timePitchNode.pitch = Float(settings.pitchSemitones * 100.0)
            eqNode.bands[0].gain = Float(settings.bassBoost)
            eqNode.bands[1].gain = settings.preset == .broadcaster ? 3.5 : 0.0
            eqNode.bands[2].gain = settings.preset == .loli ? 4.0 : 0.0
            reverbNode.wetDryMix = Float(settings.reverbMix * 80.0)
            distortionNode.wetDryMix = Float(settings.distortionMix * 75.0)
        } else {
            timePitchNode.pitch = 0; eqNode.bands[0].gain = 0; eqNode.bands[1].gain = 0; eqNode.bands[2].gain = 0
            reverbNode.wetDryMix = 0; distortionNode.wetDryMix = 0
        }
        if isRunning {
            audioEngine.mainMixerNode.outputVolume = settings.monitorEarback ? 1.0 : 0.0
        }
    }
    
    private func computeMicLevel(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0] else { return }
        let len = Int(buffer.frameLength)
        guard len > 0 else { return }
        var sum: Float = 0
        for i in stride(from: 0, to: len, by: 4) { sum += ch[i] * ch[i] }
        let norm = min(1.0, max(0.0, sqrt(sum / Float(max(1, len / 4))) * 7.5))
        DispatchQueue.main.async { self.onMicLevel?(norm) }
    }
    
    private func makeCMSampleBuffer(from pcmBuffer: AVAudioPCMBuffer, presentationTime: CMTime) -> CMSampleBuffer? {
        let asbd = pcmBuffer.format.streamDescription
        var formatDesc: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc) == noErr,
              let desc = formatDesc else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(pcmBuffer.format.sampleRate)), presentationTimeStamp: presentationTime, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: desc, sampleCount: CMItemCount(pcmBuffer.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sb) == noErr,
              let sampleBuffer = sb else { return nil }
        let status = CMSampleBufferSetDataBufferFromAudioBufferList(sampleBuffer, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcmBuffer.audioBufferList)
        return status == noErr ? sampleBuffer : nil
    }
}
