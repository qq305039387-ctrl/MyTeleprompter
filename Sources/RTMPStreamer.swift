import Foundation
import Network
import VideoToolbox
import AVFoundation
import CoreMedia

enum RTMPState: Equatable { case idle, connecting, live, error(String) }

/// 原生 RTMP / RTMPS 推流引擎（仅在直播模式启用，直接接收原生相机视频帧与音频帧）
class RTMPStreamer {
    var onStateChanged: ((RTMPState) -> Void)?
    var onBitrateUpdate: ((Double) -> Void)?
    
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.myteleprompter.rtmp", qos: .userInteractive)
    private var appName = ""; private var streamKey = ""; private var tcUrl = ""
    private var isConnected = false; private var isPublishing = false; private var startTime: CMTime?
    private var vtSession: VTCompressionSession?; private var sentVideoConfig = false
    private var audioConverter: AVAudioConverter?; private var sentAudioConfig = false
    private var bytesSentInWindow = 0; private var lastBitrateTick = Date()
    
    func start(serverURL: String, streamKey: String, width: Int32 = 720, height: Int32 = 1280, bitrateKbps: Int = 2500) {
        queue.async {
            self.stopInternal()
            let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanKey = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: cleanServer), let host = url.host,
                  let scheme = url.scheme?.lowercased(), (scheme == "rtmp" || scheme == "rtmps") else {
                self.notifyState(.error("推流地址格式无效（需 rtmp:// 或 rtmps://）")); return
            }
            guard !cleanKey.isEmpty else { self.notifyState(.error("请先填写推流码")); return }
            let isTLS = (scheme == "rtmps")
            let portVal = UInt16(url.port ?? (isTLS ? 443 : 1935))
            self.appName = url.path.split(separator: "/").map(String.init).joined(separator: "/")
            self.streamKey = cleanKey; self.tcUrl = cleanServer
            self.notifyState(.connecting)
            self.setupVideoEncoder(width: width, height: height, bitrate: bitrateKbps * 1000)
            guard let nwPort = NWEndpoint.Port(rawValue: portVal) else { self.notifyState(.error("端口号无效")); return }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: isTLS ? .tls : .tcp)
            self.connection = conn
            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready: self.isConnected = true; self.performHandshake()
                case .failed(let err): self.notifyState(.error("连接失败: \(err.localizedDescription)")); self.stopInternal()
                case .waiting(let err): self.notifyState(.error("网络等待: \(err.localizedDescription)"))
                default: break
                }
            }
            conn.start(queue: self.queue)
        }
    }
    
    func stop() { queue.async { self.stopInternal(); self.notifyState(.idle) } }
    
    private func stopInternal() {
        isPublishing = false; isConnected = false; sentVideoConfig = false; sentAudioConfig = false; startTime = nil
        if let s = vtSession { VTCompressionSessionInvalidate(s); vtSession = nil }
        audioConverter = nil; connection?.cancel(); connection = nil
    }
    
    private func notifyState(_ state: RTMPState) { DispatchQueue.main.async { self.onStateChanged?(state) } }
    
    private func performHandshake() {
        var c0c1 = Data([0x03]); c0c1.append(Data(repeating: 0, count: 8))
        var rnd = [UInt8](repeating: 0, count: 1528)
        for i in 0..<rnd.count { rnd[i] = UInt8.random(in: 0...255) }
        c0c1.append(contentsOf: rnd)
        sendRaw(c0c1) { [weak self] in
            self?.receiveExact(length: 3073) { sData in
                guard let self = self, sData.count == 3073 else { self?.notifyState(.error("RTMP 握手失败")); return }
                self.sendRaw(sData.subdata(in: 1..<1537)) { self.sendConnectAndPublishSequence() }
            }
        }
    }
    
    private func sendConnectAndPublishSequence() {
        var cs = Data(); var sizeBE = UInt32(4096).bigEndian; cs.append(Data(bytes: &sizeBE, count: 4))
        sendRTMPMessage(csid: 2, msgType: 1, streamId: 0, timestamp: 0, payload: cs)
        var body = Data(); body.append(amf0String("connect")); body.append(amf0Number(1.0))
        body.append(amf0Object([("app", amf0String(appName)), ("type", amf0String("nonprivate")), ("flashVer", amf0String("FMLE/3.0")), ("tcUrl", amf0String(tcUrl))]))
        sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: body)
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, self.isConnected else { return }
            var r = Data(); r.append(self.amf0String("releaseStream")); r.append(self.amf0Number(2.0)); r.append(Data([0x05])); r.append(self.amf0String(self.streamKey))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: r)
            var fc = Data(); fc.append(self.amf0String("FCPublish")); fc.append(self.amf0Number(3.0)); fc.append(Data([0x05])); fc.append(self.amf0String(self.streamKey))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: fc)
            var cr = Data(); cr.append(self.amf0String("createStream")); cr.append(self.amf0Number(4.0)); cr.append(Data([0x05]))
            self.sendRTMPMessage(csid: 3, msgType: 20, streamId: 0, timestamp: 0, payload: cr)
        }
        queue.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            guard let self = self, self.isConnected else { return }
            var pub = Data(); pub.append(self.amf0String("publish")); pub.append(self.amf0Number(5.0)); pub.append(Data([0x05])); pub.append(self.amf0String(self.streamKey)); pub.append(self.amf0String("live"))
            self.sendRTMPMessage(csid: 8, msgType: 20, streamId: 1, timestamp: 0, payload: pub)
            self.isPublishing = true; self.notifyState(.live); self.drainIncoming()
        }
    }
    
    private func drainIncoming() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self = self else { return }
            if isComplete || error != nil { if self.isPublishing { self.notifyState(.error("推流已断开")); self.stopInternal() }; return }
            if self.isConnected { self.drainIncoming() }
        }
    }
    
    func appendVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        queue.async {
            guard self.isPublishing, let session = self.vtSession,
                  let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if self.startTime == nil { self.startTime = pts }
            VTCompressionSessionEncodeFrame(session, imageBuffer: imageBuffer, presentationTimeStamp: pts, duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, encoded in
                guard status == noErr, let self = self, let encoded = encoded else { return }
                self.queue.async { self.handleEncodedVideo(encoded) }
            }
        }
    }
    
    func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        queue.async {
            guard self.isPublishing,
                  let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }
            var asbd = asbdPtr.pointee
            guard let inFormat = AVAudioFormat(streamDescription: &asbd) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let tsMs = self.relativeTimestampMs(pts)
            
            if self.audioConverter == nil {
                var outASBD = AudioStreamBasicDescription(
                    mSampleRate: asbd.mSampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                    mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                    mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
                )
                if let outFormat = AVAudioFormat(streamDescription: &outASBD) {
                    self.audioConverter = AVAudioConverter(from: inFormat, to: outFormat)
                    self.audioConverter?.bitRate = 64000
                }
            }
            if !self.sentAudioConfig {
                let asc: [UInt8] = asbd.mSampleRate >= 47000 ? [0x11, 0x88] : [0x12, 0x08]
                var h = Data([0xAF, 0x00]); h.append(contentsOf: asc)
                self.sendRTMPMessage(csid: 4, msgType: 8, streamId: 1, timestamp: 0, payload: h)
                self.sentAudioConfig = true
            }
            guard let converter = self.audioConverter else { return }
            let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frameCount) else { return }
            pcmBuffer.frameLength = frameCount
            
            var blockBuffer: CMBlockBuffer?
            var audioBufferList = AudioBufferList()
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &audioBufferList,
                bufferListSize: MemoryLayout<AudioBufferList>.size,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &blockBuffer
            )
            guard status == noErr else { return }
            if let src = audioBufferList.mBuffers.mData, let dst = pcmBuffer.mutableAudioBufferList.pointee.mBuffers.mData {
                memcpy(dst, src, Int(audioBufferList.mBuffers.mDataByteSize))
            }
            
            let outBuffer = AVAudioCompressedBuffer(format: converter.outputFormat, packetCapacity: 1, maximumPacketSize: 2048)
            var provided = false; var error: NSError?
            converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if provided { outStatus.pointee = .noDataNow; return nil }
                provided = true; outStatus.pointee = .haveData; return pcmBuffer
            }
            if outBuffer.byteLength > 0 {
                var flv = Data([0xAF, 0x01]); flv.append(Data(bytes: outBuffer.data, count: Int(outBuffer.byteLength)))
                self.sendRTMPMessage(csid: 4, msgType: 8, streamId: 1, timestamp: tsMs, payload: flv)
            }
        }
    }
    
    private func setupVideoEncoder(width: Int32, height: Int32, bitrate: Int) {
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: width, height: height, codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let s = session else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 60 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(s); self.vtSession = s
    }
    
    private func handleEncodedVideo(_ sampleBuffer: CMSampleBuffer) {
        guard isPublishing else { return }
        let tsMs = relativeTimestampMs(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let att = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(att?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if !sentVideoConfig, let fd = CMSampleBufferGetFormatDescription(sampleBuffer), let avcc = buildAVCC(fd) {
            var h = Data([0x17, 0x00, 0x00, 0x00, 0x00]); h.append(avcc)
            sendRTMPMessage(csid: 6, msgType: 9, streamId: 1, timestamp: 0, payload: h); sentVideoConfig = true
        }
        guard sentVideoConfig, let bb = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var len = 0; var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == kCMBlockBufferNoErr, let p = ptr else { return }
        var tag = Data([isKey ? 0x17 : 0x27, 0x01, 0x00, 0x00, 0x00]); tag.append(Data(bytes: p, count: len))
        sendRTMPMessage(csid: 6, msgType: 9, streamId: 1, timestamp: tsMs, payload: tag)
    }
    
    private func buildAVCC(_ fd: CMFormatDescription) -> Data? {
        var spsP: UnsafePointer<UInt8>?; var spsN = 0; var ppsP: UnsafePointer<UInt8>?; var ppsN = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: &spsP, parameterSetSizeOut: &spsN, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 1, parameterSetPointerOut: &ppsP, parameterSetSizeOut: &ppsN, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
              let sps = spsP, let pps = ppsP, spsN >= 4 else { return nil }
        var d = Data([0x01, sps[1], sps[2], sps[3], 0xFF, 0xE1])
        var sl = UInt16(spsN).bigEndian; d.append(Data(bytes: &sl, count: 2)); d.append(Data(bytes: sps, count: spsN))
        d.append(0x01)
        var pl = UInt16(ppsN).bigEndian; d.append(Data(bytes: &pl, count: 2)); d.append(Data(bytes: pps, count: ppsN))
        return d
    }
    
    private func sendRTMPMessage(csid: UInt8, msgType: UInt8, streamId: UInt32, timestamp: UInt32, payload: Data) {
        let cs = 4096; var pkt = Data(); var off = 0
        while off < payload.count {
            let end = min(off + cs, payload.count)
            if off == 0 {
                pkt.append(csid & 0x3F)
                let ts = min(timestamp, 0xFFFFFF)
                pkt.append(UInt8((ts >> 16) & 0xFF)); pkt.append(UInt8((ts >> 8) & 0xFF)); pkt.append(UInt8(ts & 0xFF))
                let l = payload.count
                pkt.append(UInt8((l >> 16) & 0xFF)); pkt.append(UInt8((l >> 8) & 0xFF)); pkt.append(UInt8(l & 0xFF))
                pkt.append(msgType); var sid = streamId.littleEndian; pkt.append(Data(bytes: &sid, count: 4))
            } else { pkt.append(0xC0 | (csid & 0x3F)) }
            pkt.append(payload.subdata(in: off..<end)); off = end
        }
        sendRaw(pkt, completion: nil)
        bytesSentInWindow += pkt.count
        let now = Date(); let el = now.timeIntervalSince(lastBitrateTick)
        if el >= 1.5 {
            let kbps = (Double(bytesSentInWindow) * 8.0 / 1000.0) / el
            bytesSentInWindow = 0; lastBitrateTick = now
            DispatchQueue.main.async { self.onBitrateUpdate?(kbps) }
        }
    }
    
    private func sendRaw(_ d: Data, completion: (() -> Void)?) { connection?.send(content: d, completion: .contentProcessed { _ in completion?() }) }
    private func receiveExact(length: Int, accumulated: Data = Data(), completion: @escaping (Data) -> Void) {
        let rem = length - accumulated.count
        if rem <= 0 { completion(accumulated); return }
        connection?.receive(minimumIncompleteLength: 1, maximumLength: rem) { [weak self] data, _, _, _ in
            guard let data = data, !data.isEmpty else { completion(accumulated); return }
            var next = accumulated; next.append(data)
            self?.receiveExact(length: length, accumulated: next, completion: completion)
        }
    }
    private func relativeTimestampMs(_ pts: CMTime) -> UInt32 {
        guard let start = startTime else { return 0 }
        return UInt32(max(0, CMTimeGetSeconds(CMTimeSubtract(pts, start)) * 1000.0))
    }
    private func amf0String(_ s: String) -> Data {
        let u = Data(s.utf8); var d = Data([0x02]); var l = UInt16(u.count).bigEndian; d.append(Data(bytes: &l, count: 2)); d.append(u); return d
    }
    private func amf0Number(_ v: Double) -> Data { var d = Data([0x00]); var b = v.bitPattern.bigEndian; d.append(Data(bytes: &b, count: 8)); return d }
    private func amf0Object(_ pairs: [(String, Data)]) -> Data {
        var d = Data([0x03])
        for (k, v) in pairs { let kd = Data(k.utf8); var l = UInt16(kd.count).bigEndian; d.append(Data(bytes: &l, count: 2)); d.append(kd); d.append(v) }
        d.append(contentsOf: [0x00, 0x00, 0x09]); return d
    }
}
