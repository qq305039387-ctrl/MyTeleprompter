import Foundation
import AVFoundation
import CoreMedia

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
    
    init() { setupAudioGraph() }
    
    private func setupAudioGraph() {
        eqNode.bands[0].filterType = .lowShelf; eqNode.bands[0].frequency = 140; eqNode.bands[0].bypass = false
        eqNode.bands[1].filterType = .parametric; eqNode.bands[1].frequency = 1400; eqNode.bands[1].bandwidth = 1.0; eqNode.bands[1].bypass = false
        eqNode.bands[2].filterType = .highShelf; eqNode.bands[2].frequency = 4800; eqNode.bands[2].bypass = false
        distortionNode.loadFactoryPreset(.speechRadioTower); distortionNode.wetDryMix = 0
        reverbNode.loadFactoryPreset(.mediumHall); reverbNode.wetDryMix = 0
        
        audioEngine.attach(eqNode); audioEngine.attach(timePitchNode)
        audioEngine.attach(distortionNode); audioEngine.attach(reverbNode); audioEngine.attach(tapMixer)
    }
    
    func start(settings: VoiceChangerSettings) {
        self.currentSettings = settings
        applySettings(settings)
        guard !isRunning else { return }
        
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try? session.setPreferredIOBufferDuration(0.01)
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
        
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.onRawBuffer?(buffer)
        }
        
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
        if (try? audioEngine.start()) != nil { isRunning = true }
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
        audioEngine.mainMixerNode.outputVolume = settings.monitorEarback ? 1.0 : 0.0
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
