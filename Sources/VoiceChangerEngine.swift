import Foundation
import AVFoundation
import CoreMedia

/// 统一音频与实时变声引擎：
/// - 原始干声分流给 VoiceGlide（确保变声时语音跟随依然 100% 精准）
/// - 变声后湿声实时输出给：音量条、本地录像 (AVAssetWriter)、纯录音 (AVAudioFile)、直播推流 (RTMPStreamer) 及可选耳返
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
    
    private var isRunning = false
    private var isConfigured = false
    private var currentSettings = VoiceChangerSettings()
    
    init() {
        setupAudioGraph()
    }
    
    private func setupAudioGraph() {
        // 3 段 EQ（低音磁性 / 中频清晰度 / 高频清脆）
        let lowBand = eqNode.bands[0]
        lowBand.filterType = .lowShelf
        lowBand.frequency = 140
        lowBand.gain = 0
        lowBand.bypass = false
        
        let midBand = eqNode.bands[1]
        midBand.filterType = .parametric
        midBand.frequency = 1400
        midBand.bandwidth = 1.0
        midBand.gain = 0
        midBand.bypass = false
        
        let highBand = eqNode.bands[2]
        highBand.filterType = .highShelf
        highBand.frequency = 4800
        highBand.gain = 0
        highBand.bypass = false
        
        distortionNode.loadFactoryPreset(.speechRadioTower)
        distortionNode.wetDryMix = 0
        
        reverbNode.loadFactoryPreset(.mediumHall)
        reverbNode.wetDryMix = 0
        
        audioEngine.attach(eqNode)
        audioEngine.attach(timePitchNode)
        audioEngine.attach(distortionNode)
        audioEngine.attach(reverbNode)
        audioEngine.attach(tapMixer)
    }
    
    func start(settings: VoiceChangerSettings) {
        self.currentSettings = settings
        applySettings(settings)
        guard !isRunning else { return }
        
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try? session.setPreferredIOBufferDuration(0.01) // 10ms 超低延迟缓冲
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
        
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else { return }
        
        if !isConfigured {
            audioEngine.connect(inputNode, to: eqNode, format: inputFormat)
            audioEngine.connect(eqNode, to: timePitchNode, format: inputFormat)
            audioEngine.connect(timePitchNode, to: distortionNode, format: inputFormat)
            audioEngine.connect(distortionNode, to: reverbNode, format: inputFormat)
            audioEngine.connect(reverbNode, to: tapMixer, format: inputFormat)
            audioEngine.connect(tapMixer, to: audioEngine.mainMixerNode, format: inputFormat)
            isConfigured = true
        }
        
        // 1. 原始干声监听（专供 VoiceGlide 离线语音识别）
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.onRawBuffer?(buffer)
        }
        
        // 2. 变声后湿声监听（专供录像、直播、录音与音量条）
        tapMixer.removeTap(onBus: 0)
        tapMixer.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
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
        guard isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        tapMixer.removeTap(onBus: 0)
        audioEngine.stop()
        isRunning = false
    }
    
    func applySettings(_ settings: VoiceChangerSettings) {
        self.currentSettings = settings
        if settings.isEnabled {
            timePitchNode.pitch = Float(settings.pitchSemitones * 100.0) // cents
            eqNode.bands[0].gain = Float(settings.bassBoost)
            eqNode.bands[1].gain = settings.preset == .broadcaster ? 3.5 : 0.0
            eqNode.bands[2].gain = settings.preset == .loli ? 4.0 : 0.0
            reverbNode.wetDryMix = Float(settings.reverbMix * 80.0)
            distortionNode.wetDryMix = Float(settings.distortionMix * 75.0)
        } else {
            timePitchNode.pitch = 0
            eqNode.bands[0].gain = 0
            eqNode.bands[1].gain = 0
            eqNode.bands[2].gain = 0
            reverbNode.wetDryMix = 0
            distortionNode.wetDryMix = 0
        }
        audioEngine.mainMixerNode.outputVolume = settings.monitorEarback ? 1.0 : 0.0
    }
    
    private func computeMicLevel(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0] else { return }
        let len = Int(buffer.frameLength)
        guard len > 0 else { return }
        var sum: Float = 0
        for i in stride(from: 0, to: len, by: 4) {
            sum += ch[i] * ch[i]
        }
        let rms = sqrt(sum / Float(max(1, len / 4)))
        let norm = min(1.0, max(0.0, rms * 7.5))
        DispatchQueue.main.async { self.onMicLevel?(norm) }
    }
    
    private func makeCMSampleBuffer(from pcmBuffer: AVAudioPCMBuffer, presentationTime: CMTime) -> CMSampleBuffer? {
        let asbd = pcmBuffer.format.streamDescription
        var formatDesc: CMAudioFormatDescription?
        let s1 = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: asbd,
            layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard s1 == noErr, let desc = formatDesc else { return nil }
        
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(pcmBuffer.format.sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sb: CMSampleBuffer?
        let s2 = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: desc,
            sampleCount: CMItemCount(pcmBuffer.frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sb
        )
        guard s2 == noErr, let sampleBuffer = sb else { return nil }
        let s3 = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: pcmBuffer.audioBufferList
        )
        return s3 == noErr ? sampleBuffer : nil
    }
}
