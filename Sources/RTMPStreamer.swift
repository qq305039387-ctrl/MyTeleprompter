import Foundation
import Network
import VideoToolbox
import AVFoundation
import CoreMedia

enum RTMPState: Equatable {
    case idle
    case connecting
    case live
    case error(String)
}

/// 零第三方依赖的原生 RTMP / RTMPS 推流引擎（支持抖音、视频号、YouTube、TikTok）
class RTMPStreamer {
    var onStateChanged: ((RTMPState) -> Void)?
    var onBitrateUpdate: ((Double) -> Void)?
    
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.myteleprompter.rtmp", qos: .userInteractive)
    
    private var appName: String = ""
    private var streamKey: String = ""
    private var tcUrl: String = ""
    
    private var isConnected = false
    private var isPublishing = false
    private var startTime: CMTime?
    
    // H.264 硬件编码器
    private var vtSession: VTCompressionSession?
    private var sentVideoConfig = false
    
    // AAC 音频编码器
    private var audioConverter: AVAudioConverter?
    private var sentAudioConfig = false
    
    // 码率统计
    private var bytesSentInWindow: Int = 0
    private var lastBitrateTick: Date = Date()
    
    func start(serverURL: String, streamKey: String, width: Int32 = 720, height: Int32 = 1280, bitrateKbps: Int = 2500) {
        queue.async {
            self.stopInternal()
            
            let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanKey = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
            
            guard let url = URL(string: cleanServer),
                  let host = url.host,
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "rtmp" || scheme == "rtmps") else {
                self.notifyState(.error("推流地址格式无效（需 rtmp:// 或 rtmps://）"))
                return
            }
            
            guard !cleanKey.isEmpty else {
                self.notifyState(.error("请先填写推流码 (Stream Key)"))
                return
            }
            
            let isTLS = (scheme == "rtmps")
            let portVal = UInt16(url.port ?? (isTLS ? 443 : 1935))
            let pathParts = url.path.split(separator: "/").map(String.init)
            self.appName = pathParts.joined(separator: "/")
            self.streamKey = cleanKey
            self.tcUrl = cleanServer
            
            self.notifyState(.connecting)
            self.setupVideoEncoder(width: width, height: height, bitrate: bitrateKbps * 1000)
            
            let params: NWParameters = isTLS ? .tls : .tcp
            let nwHost = NWEndpoint.Host(host)
            guard let nwPort = NWEndpoint.Port(rawValue: portVal) else {
                self.notifyState(.error("端口号无效"))
                return
            }
            
            let conn = NWConnection(host: nwHost, port: nwPort, using: params)
            self.connection = conn
            
            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.performHandshake()
                case .failed(let err):
                    self.notifyState(.error("连接失败: \(err.localizedDescription)"))
                    self.stopInternal()
                case .waiting(let err):
                    self.notifyState(.error("网络等待中: \(err.localizedDescription)"))
                default:
                    break
                }
            }
            conn.start(queue: self.queue)
        }
    }
    
    func stop() {
        queue.async {
            self.stopInternal()
            self.notifyState(.idle)
        }
    }
    
    private func stopInternal() {
        isPublishing = false
        isConnected = false
        sentVideoConfig = false
        sentAudioConfig = false
        startTime = nil
        
        if let session = vtSession {
            VTCompressionSessionInvalidate(session)
            vtSession = nil
        }
        audioConverter = nil
        connection?.cancel()
        connection = nil
    }
    
    private func notifyState(_ state: RTMPState) {
        DispatchQueue.main.async {
            self.onStateChanged?(state)
        }
    }
    
    // MARK: - RTMP 握手与信令
    private func performHandshake() {
        var c0c1 = Data([0x03])
        c0c1.append(Data(repeating: 0, count: 8)) // timestamp + zero
        var randomBytes = [UInt8](repeating: 0, count: 1528)
        for i in 0..<randomBytes.count { randomBytes[i] = UInt8.random(in: 0...255) }
        c0c1.append(contentsOf: randomBytes)
        
        sendRaw(c0c1) { [weak self] in
            // 读取 S0 (1) + S1 (1536) + S2 (1536) = 3073 bytes
            self?.receiveExact(length: 3073) { sData in
                guard let self = self, sData.count == 3073 else {
                    self?.notifyState(.error("RTMP 握手失败"))
                    return
                }
                let s1 = sData.subdata(in: 1..<1537)
                self.sendRaw(s1) {
                    self.sendConnectAndPublishSequence()
                }
            }
        }
    }
    
    private func sendConnectAndPublishSequence() {
        // 1. Set Chunk Size = 4096
        var chunkSizePayload = Data()
        var sizeBE = UInt32(4096).bigEndian
        chunkSizePayload.append(Data(bytes: &sizeBE, count: 4))
        sendRTMPMessage(csid: 2, msgType: 1, streamId: 0, timestamp: 0, payload: chunkSizePayload)
        
        // 2. connect
        var connectBody = Data()
        connectBody.append(amf0String("connect"))
        connectBody.append(amf0Number(1.0))
        connectBody.append(amf0Object([
            ("app", amf0String(appName)),
            ("type", amf0String("nonprivate")),
            ("flashVer", amf0String("FMLE/3.0 (compatible; MyTeleprompter)")),
            ("tcUrl", amf0String(tcUrl))
        ]))
        sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: connectBody)
        
        // 3. releaseStream + FCPublish + createStream + publish（延迟分步发送确保兼容各大平台）
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, self.isConnected else { return }
            
            var releaseBody = Data()
            releaseBody.append(self.amf0String("releaseStream"))
            releaseBody.append(self.amf0Number(2.0))
            releaseBody.append(Data([0x05])) // null
            releaseBody.append(self.amf0String(self.streamKey))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: releaseBody)
            
            var fcBody = Data()
            fcBody.append(self.amf0String("FCPublish"))
            fcBody.append(self.amf0Number(3.0))
            fcBody.append(Data([0x05]))
            fcBody.append(self.amf0String(self.streamKey))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: fcBody)
            
            var createBody = Data()
            createBody.append(self.amf0String("createStream"))
            createBody.append(self.amf0Number(4.0))
            createBody.append(Data([0x05]))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: createBody)
        }
        
        queue.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            guard let self = self, self.isConnected else { return }
            var pubBody = Data()
            pubBody.append(self.amf0String("publish"))
            pubBody.append(self.amf0Number(5.0))
            pubBody.append(Data([0x05]))
            pubBody.append(self.amf0String(self.streamKey))
            pubBody.append(self.amf0String("live"))
            self.sendRTMPMessage(csid: 8, msgType: 20, streamId: 1, timestamp: 0, payload: pubBody)
            
            self.isPublishing = true
            self.notifyState(.live)
            self.drainIncoming()
        }
    }
    
    private func drainIncoming() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self = self else { return }
            if isComplete || error != nil {
                if self.isPublishing {
                    self.notifyState(.error("推流连接已断开"))
                    self.stopInternal()
                }
                return
            }
            if self.isConnected {
                self.drainIncoming()
            }
        }
    }
    
    // MARK: - 接收相机视频帧并硬件编码推流
    func appendVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        queue.async {
            guard self.isPublishing,
                  let session = self.vtSession,
                  let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if self.startTime == nil { self.startTime = pts }
            let duration = CMSampleBufferGetDuration(sampleBuffer)
            
            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: imageBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: nil,
                infoFlagsOut: nil
            ) { [weak self] status, _, encodedBuffer in
                guard status == noErr, let self = self, let encodedBuffer = encodedBuffer else { return }
                self.queue.async {
                    self.handleEncodedVideo(encodedBuffer)
                }
            }
        }
    }
    
    private func setupVideoEncoder(width: Int32, height: Int32, bitrate: Int) {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session = session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 60 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.vtSession = session
    }
    
    private func handleEncodedVideo(_ sampleBuffer: CMSampleBuffer) {
        guard isPublishing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let tsMs = relativeTimestampMs(pts)
        
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        
        if !sentVideoConfig, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if let avcc = buildAVCDecoderConfigurationRecord(formatDesc: formatDesc) {
                var header = Data([0x17, 0x00, 0x00, 0x00, 0x00])
                header.append(avcc)
                sendRTMPMessage(csid: 6, msgType: 9, streamId: 1, timestamp: 0, payload: header)
                sentVideoConfig = true
            }
        }
        
        guard sentVideoConfig, let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLen = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPointer) == kCMBlockBufferNoErr,
              let ptr = dataPointer else { return }
        
        var flvTag = Data([isKeyframe ? 0x17 : 0x27, 0x01, 0x00, 0x00, 0x00])
        flvTag.append(Data(bytes: ptr, count: totalLen))
        sendRTMPMessage(csid: 6, msgType: 9, streamId: 1, timestamp: tsMs, payload: flvTag)
    }
    
    private func buildAVCDecoderConfigurationRecord(formatDesc: CMFormatDescription) -> Data? {
        var spsPtr: UnsafePointer<UInt8>?
        var spsSize = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsSize = 0
        
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr, parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr, parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              let sps = spsPtr, let pps = ppsPtr, spsSize >= 4 else { return nil }
        
        var data = Data()
        data.append(0x01) // configurationVersion
        data.append(sps[1]) // AVCProfileIndication
        data.append(sps[2]) // profile_compatibility
        data.append(sps[3]) // AVCLevelIndication
        data.append(0xFF) // lengthSizeMinusOne = 3 (4 bytes)
        data.append(0xE1) // numOfSequenceParameterSets = 1
        var spsLenBE = UInt16(spsSize).bigEndian
        data.append(Data(bytes: &spsLenBE, count: 2))
        data.append(Data(bytes: sps, count: spsSize))
        data.append(0x01) // numOfPictureParameterSets = 1
        var ppsLenBE = UInt16(ppsSize).bigEndian
        data.append(Data(bytes: &ppsLenBE, count: 2))
        data.append(Data(bytes: pps, count: ppsSize))
        return data
    }
    
    // MARK: - 接收音频帧并 AAC 编码推流
    func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        queue.async {
            guard self.isPublishing,
                  let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)?.pointee else { return }
            
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let tsMs = self.relativeTimestampMs(pts)
            
            guard let inFormat = AVAudioFormat(streamDescription: &UnsafeMutablePointer(mutating: CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)!).pointee) else { return }
            
            if self.audioConverter == nil {
                var outASBD = AudioStreamBasicDescription(
                    mSampleRate: asbd.mSampleRate,
                    mFormatID: kAudioFormatMPEG4AAC,
                    mFormatFlags: 0,
                    mBytesPerPacket: 0,
                    mFramesPerPacket: 1024,
                    mBytesPerFrame: 0,
                    mChannelsPerFrame: 1,
                    mBitsPerChannel: 0,
                    mReserved: 0
                )
                if let outFormat = AVAudioFormat(streamDescription: &outASBD) {
                    self.audioConverter = AVAudioConverter(from: inFormat, to: outFormat)
                    self.audioConverter?.bitRate = 64000
                }
            }
            
            if !self.sentAudioConfig {
                // AAC-LC 44.1kHz Mono AudioSpecificConfig: 0x12 0x08 (or 48kHz: 0x11 0x88)
                let asc: [UInt8] = asbd.mSampleRate >= 47000 ? [0x11, 0x88] : [0x12, 0x08]
                var header = Data([0xAF, 0x00])
                header.append(contentsOf: asc)
                self.sendRTMPMessage(csid: 4, msgType: 8, streamId: 1, timestamp: 0, payload: header)
                self.sentAudioConfig = true
            }
            
            guard let converter = self.audioConverter else { return }
            let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frameCount) else { return }
            pcmBuffer.frameLength = frameCount
            
            var blockBuffer: CMBlockBuffer?
            var audioBufferList = AudioBufferList()
            CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: &audioBufferList,
                bufferListSize: MemoryLayout<AudioBufferList>.size,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
            
            if let src = audioBufferList.mBuffers.mData, let dst = pcmBuffer.mutableAudioBufferList.pointee.mBuffers.mData {
                memcpy(dst, src, Int(audioBufferList.mBuffers.mDataByteSize))
            }
            
            let outBuffer = AVAudioCompressedBuffer(format: converter.outputFormat, packetCapacity: 1, maximumPacketSize: 2048)
            var provided = false
            var error: NSError?
            converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return pcmBuffer
            }
            
            if outBuffer.byteLength > 0 {
                var flvAudio = Data([0xAF, 0x01])
                flvAudio.append(Data(bytes: outBuffer.data, count: Int(outBuffer.byteLength)))
                self.sendRTMPMessage(csid: 4, msgType: 8, streamId: 1, timestamp: tsMs, payload: flvAudio)
            }
        }
    }
    
    // MARK: - RTMP 分块与网络发送
    private func sendRTMPMessage(csid: UInt8, msgType: UInt8, streamId: UInt32, timestamp: UInt32, payload: Data) {
        let chunkSize = 4096
        var packet = Data()
        var offset = 0
        
        while offset < payload.count {
            let end = min(offset + chunkSize, payload.count)
            if offset == 0 {
                // Type 0 header (12 bytes)
                packet.append(csid & 0x3F)
                let ts = min(timestamp, 0xFFFFFF)
                packet.append(UInt8((ts >> 16) & 0xFF))
                packet.append(UInt8((ts >> 8) & 0xFF))
                packet.append(UInt8(ts & 0xFF))
                
                let len = payload.count
                packet.append(UInt8((len >> 16) & 0xFF))
                packet.append(UInt8((len >> 8) & 0xFF))
                packet.append(UInt8(len & 0xFF))
                
                packet.append(msgType)
                var sidLE = streamId.littleEndian
                packet.append(Data(bytes: &sidLE, count: 4))
            } else {
                // Type 3 continuation header (1 byte)
                packet.append(0xC0 | (csid & 0x3F))
            }
            packet.append(payload.subdata(in: offset..<end))
            offset = end
        }
        
        sendRaw(packet, completion: nil)
        
        // 更新码率统计
        bytesSentInWindow += packet.count
        let now = Date()
        let elapsed = now.timeIntervalSince(lastBitrateTick)
        if elapsed >= 1.5 {
            let kbps = (Double(bytesSentInWindow) * 8.0 / 1000.0) / elapsed
            bytesSentInWindow = 0
            lastBitrateTick = now
            DispatchQueue.main.async {
                self.onBitrateUpdate?(kbps)
            }
        }
    }
    
    private func sendRaw(_ data: Data, completion: (() -> Void)?) {
        connection?.send(content: data, completion: .contentProcessed { _ in
            completion?()
        })
    }
    
    private func receiveExact(length: Int, accumulated: Data = Data(), completion: @escaping (Data) -> Void) {
        let remaining = length - accumulated.count
        if remaining <= 0 {
            completion(accumulated)
            return
        }
        connection?.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, _, _ in
            guard let data = data, !data.isEmpty else {
                completion(accumulated)
                return
            }
            var next = accumulated
            next.append(data)
            self?.receiveExact(length: length, accumulated: next, completion: completion)
        }
    }
    
    private func relativeTimestampMs(_ pts: CMTime) -> UInt32 {
        guard let start = startTime else { return 0 }
        let sec = CMTimeGetSeconds(CMTimeSubtract(pts, start))
        return UInt32(max(0, sec * 1000.0))
    }
    
    // MARK: - AMF0 编码辅助
    private func amf0String(_ str: String) -> Data {
        let utf8 = Data(str.utf8)
        var d = Data([0x02])
        var lenBE = UInt16(utf8.count).bigEndian
        d.append(Data(bytes: &lenBE, count: 2))
        d.append(utf8)
        return d
    }
    
    private func amf0Number(_ val: Double) -> Data {
        var d = Data([0x00])
        var bits = val.bitPattern.bigEndian
        d.append(Data(bytes: &bits, count: 8))
        return d
    }
    
    private func amf0Object(_ pairs: [(String, Data)]) -> Data {
        var d = Data([0x03])
        for (k, v) in pairs {
            let kData = Data(k.utf8)
            var lenBE = UInt16(kData.count).bigEndian
            d.append(Data(bytes: &lenBE, count: 2))
            d.append(kData)
            d.append(v)
        }
        d.append(contentsOf: [0x00, 0x00, 0x09])
        return d
    }
}
