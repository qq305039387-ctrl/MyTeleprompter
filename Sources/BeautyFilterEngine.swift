import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import Metal
import UIKit
import AVFoundation

/// 旗舰级统一 GPU 视觉引擎：
/// - 美颜（磨皮、美白、红润、瘦脸、大眼）
/// - 实时照片换脸（自动提取源脸部、羽化融合、肤色亮度适配、跟随转头/远近）
/// - 隐私遮挡（人脸柔焦 / 隐私马赛克）
/// - EMA 平滑防抖 + 发热智能降频保护（适配 iPhone 15 Pro Max 长时间稳帧）
class BeautyFilterEngine {
    let ciContext: CIContext
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0
    
    // Vision 人脸追踪与 EMA 平滑状态
    private var frameCounter: Int = 0
    private let visionQueue = DispatchQueue(label: "com.myteleprompter.vision", qos: .userInitiated)
    private var isDetectingFace = false
    private let stateLock = NSLock()
    
    private var smoothFaceBox: CGRect?
    private var smoothRollAngle: CGFloat = 0
    private var smoothLeftEye: CGPoint?
    private var smoothRightEye: CGPoint?
    private var smoothLeftCheek: CGPoint?
    private var smoothRightCheek: CGPoint?
    private var missedFaceFrames: Int = 0
    
    // 源换脸照片缓存
    private var sourceFaceCropped: CIImage?
    private var sourceFaceCenterOffset: CGPoint = .zero
    private var sourceFaceRoll: CGFloat = 0
    private var sourceFaceLuma: CGFloat = 0.55
    
    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        } else {
            self.ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }
    }
    
    // MARK: - 加载用户从相册选择的换脸目标照片
    func loadSourceFace(from uiImage: UIImage, completion: @escaping (Bool, String) -> Void) {
        visionQueue.async { [weak self] in
            guard let self = self else { return }
            let normalized = self.fixOrientation(uiImage)
            guard let cgImage = normalized.cgImage else {
                DispatchQueue.main.async { completion(false, "无法读取照片") }
                return
            }
            let ciImage = CIImage(cgImage: cgImage)
            let extent = ciImage.extent
            
            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([request])
            
            guard let face = request.results?.first else {
                DispatchQueue.main.async { completion(false, "照片中未检测到清晰正脸，请换一张") }
                return
            }
            
            let box = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
            let expanded = box.insetBy(dx: -box.width * 0.14, dy: -box.height * 0.14).intersection(extent)
            let cropped = ciImage.cropped(to: expanded)
                .transformed(by: CGAffineTransform(translationX: -expanded.minX, y: -expanded.minY))
            
            var roll: CGFloat = 0
            if let lm = face.landmarks,
               let lPts = lm.leftEye?.normalizedPoints, !lPts.isEmpty,
               let rPts = lm.rightEye?.normalizedPoints, !rPts.isEmpty {
                let lAvg = self.averagePoint(lPts)
                let rAvg = self.averagePoint(rPts)
                let lPos = CGPoint(x: box.minX + lAvg.x * box.width, y: box.minY + lAvg.y * box.height)
                let rPos = CGPoint(x: box.minX + rAvg.x * box.width, y: box.minY + rAvg.y * box.height)
                roll = atan2(rPos.y - lPos.y, rPos.x - lPos.x)
            }
            
            let avgLuma = self.computeAverageLuma(of: cropped)
            
            self.stateLock.lock()
            self.sourceFaceCropped = cropped
            self.sourceFaceRoll = roll
            self.sourceFaceLuma = avgLuma
            self.stateLock.unlock()
            
            DispatchQueue.main.async { completion(true, "已锁定目标人脸，随时开启换脸") }
        }
    }
    
    var hasSourceFace: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return sourceFaceCropped != nil
    }
    
    // MARK: - 主渲染管线（美颜 + 换脸/遮挡）
    func process(pixelBuffer: CVPixelBuffer, beauty: BeautySettings, faceSwap: FaceSwapSettings) -> (CIImage, CVPixelBuffer) {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        
        let needsVision = beauty.slimFace > 0.01 || beauty.bigEyes > 0.01 || faceSwap.isEnabled
        if !beauty.isEnabled && !faceSwap.isEnabled {
            return (image, pixelBuffer)
        }
        
        // 根据设备热状态动态调整 Vision 追踪间隔，防止长时间直播发烫掉帧
        frameCounter += 1
        let thermal = ProcessInfo.processInfo.thermalState
        let detectInterval = (thermal == .serious || thermal == .critical) ? 4 : 2
        
        if needsVision, frameCounter % detectInterval == 0, !isDetectingFace {
            isDetectingFace = true
            let bufferCopy = pixelBuffer
            visionQueue.async { [weak self] in
                self?.detectLiveFace(in: bufferCopy, imageSize: extent.size)
                self?.isDetectingFace = false
            }
        }
        
        // 读取平滑后的人脸坐标快照
        stateLock.lock()
        let faceBox = smoothFaceBox
        let rollAngle = smoothRollAngle
        let leftEye = smoothLeftEye
        let rightEye = smoothRightEye
        let leftCheek = smoothLeftCheek
        let rightCheek = smoothRightCheek
        let srcFace = sourceFaceCropped
        let srcRoll = sourceFaceRoll
        let srcLuma = sourceFaceLuma
        stateLock.unlock()
        
        // 1. 磨皮
        if beauty.smooth > 0.01 {
            let noiseFilter = CIFilter.noiseReduction()
            noiseFilter.inputImage = image
            noiseFilter.noiseLevel = Float(0.02 + beauty.smooth * 0.08)
            noiseFilter.sharpness = Float(max(0.15, 0.55 - beauty.smooth * 0.35))
            if let smoothed = noiseFilter.outputImage {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = smoothed
                blur.radius = Float(beauty.smooth * 2.1)
                if let blurred = blur.outputImage?.cropped(to: extent) {
                    let alphaFilter = CIFilter.colorMatrix()
                    alphaFilter.inputImage = blurred
                    alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(beauty.smooth * 0.36))
                    if let softLayer = alphaFilter.outputImage {
                        let blend = CIFilter.sourceOverCompositing()
                        blend.inputImage = softLayer
                        blend.backgroundImage = smoothed
                        if let out = blend.outputImage?.cropped(to: extent) { image = out }
                    }
                } else {
                    image = smoothed.cropped(to: extent)
                }
            }
        }
        
        // 2. 美白
        if beauty.whiten > 0.01 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = image
            exposure.ev = Float(beauty.whiten * 0.40)
            if let exposed = exposure.outputImage {
                let controls = CIFilter.colorControls()
                controls.inputImage = exposed
                controls.brightness = Float(beauty.whiten * 0.04)
                controls.contrast = Float(1.0 + beauty.whiten * 0.04)
                if let out = controls.outputImage { image = out }
            }
        }
        
        // 3. 红润
        if beauty.rosy > 0.01 {
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            let rBoost = CGFloat(beauty.rosy * 0.06)
            matrix.rVector = CIVector(x: 1.0 + rBoost, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: 1.0 + rBoost * 0.25, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: 1.0 - rBoost * 0.15, w: 0)
            matrix.biasVector = CIVector(x: rBoost * 0.3, y: 0, z: 0, w: 0)
            if let out = matrix.outputImage { image = out }
        }
        
        // 4. 大眼 & 瘦脸
        if let box = faceBox {
            if beauty.bigEyes > 0.01 {
                let eyeRadius = Float(box.width * 0.22)
                let eyeScale = Float(beauty.bigEyes * 0.28)
                if let le = leftEye { image = applyBump(to: image, center: le, radius: eyeRadius, scale: eyeScale, extent: extent) }
                if let re = rightEye { image = applyBump(to: image, center: re, radius: eyeRadius, scale: eyeScale, extent: extent) }
            }
            if beauty.slimFace > 0.01 {
                let cheekRadius = Float(box.width * 0.42)
                let slimScale = -Float(beauty.slimFace * 0.24)
                if let lc = leftCheek { image = applyBump(to: image, center: lc, radius: cheekRadius, scale: slimScale, extent: extent) }
                if let rc = rightCheek { image = applyBump(to: image, center: rc, radius: cheekRadius, scale: slimScale, extent: extent) }
            }
            
            // 5. 实时换脸 / 隐私遮挡（柔焦或马赛克）
            switch faceSwap.mode {
            case .off:
                break
            case .photoSwap:
                if let src = srcFace {
                    image = applyPhotoFaceSwap(
                        to: image,
                        sourceFace: src,
                        sourceRoll: srcRoll,
                        sourceLuma: srcLuma,
                        targetBox: box,
                        targetRoll: rollAngle,
                        settings: faceSwap,
                        extent: extent
                    )
                }
            case .faceBlur:
                image = applyFacePrivacyMask(to: image, targetBox: box, isMosaic: false, intensity: faceSwap.maskIntensity, extent: extent)
            case .mosaic:
                image = applyFacePrivacyMask(to: image, targetBox: box, isMosaic: true, intensity: faceSwap.maskIntensity, extent: extent)
            }
        }
        
        let finalImage = image.cropped(to: extent)
        if let outBuffer = renderToPixelBuffer(ciImage: finalImage, width: Int(extent.width), height: Int(extent.height)) {
            return (finalImage, outBuffer)
        }
        return (finalImage, pixelBuffer)
    }
    
    // MARK: - GPU 实时照片换脸合成（缩放 + 旋转对齐 + 椭圆羽化 + 肤色亮度适配）
    private func applyPhotoFaceSwap(
        to baseImage: CIImage,
        sourceFace: CIImage,
        sourceRoll: CGFloat,
        sourceLuma: CGFloat,
        targetBox: CGRect,
        targetRoll: CGFloat,
        settings: FaceSwapSettings,
        extent: CGRect
    ) -> CIImage {
        let srcSize = sourceFace.extent.size
        guard srcSize.width > 10 && srcSize.height > 10 else { return baseImage }
        
        // 1. 肤色亮度自适应匹配
        var adjustedFace = sourceFace
        if settings.colorMatch > 0.05 {
            let livePatch = baseImage.cropped(to: targetBox.intersection(extent))
            let liveLuma = computeAverageLuma(of: livePatch)
            let delta = (liveLuma - sourceLuma) * CGFloat(settings.colorMatch) * 1.4
            let clampedEV = max(-0.7, min(0.7, Float(delta)))
            let expFilter = CIFilter.exposureAdjust()
            expFilter.inputImage = adjustedFace
            expFilter.ev = clampedEV
            if let out = expFilter.outputImage { adjustedFace = out }
        }
        
        // 2. 构建柔软椭圆形羽化遮罩
        let radius = min(srcSize.width, srcSize.height) * 0.48
        let innerRadius = radius * CGFloat(max(0.15, 1.0 - settings.feather))
        let maskCenter = CIVector(x: srcSize.width * 0.5, y: srcSize.height * 0.5)
        guard let radial = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": maskCenter,
            "inputRadius0": innerRadius,
            "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(settings.opacity)),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: sourceFace.extent) else {
            return baseImage
        }
        
        // 3. 计算对齐变换（居中 -> 缩放 -> 跟随头部倾斜旋转 -> 平移到目标人脸中心）
        let scaleX = (targetBox.width * CGFloat(settings.scaleAdjust)) / srcSize.width
        let scaleY = (targetBox.height * CGFloat(settings.scaleAdjust)) / srcSize.height
        let rotDelta = targetRoll - sourceRoll
        let targetCenter = CGPoint(
            x: targetBox.midX,
            y: targetBox.midY + targetBox.height * CGFloat(settings.verticalOffset)
        )
        
        var transform = CGAffineTransform(translationX: -srcSize.width * 0.5, y: -srcSize.height * 0.5)
        transform = transform.concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
        transform = transform.concatenating(CGAffineTransform(rotationAngle: rotDelta))
        transform = transform.concatenating(CGAffineTransform(translationX: targetCenter.x, y: targetCenter.y))
        
        let placedFace = adjustedFace.transformed(by: transform)
        let placedMask = radial.transformed(by: transform)
        
        guard let blended = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: placedFace,
            kCIInputBackgroundImageKey: baseImage,
            kCIInputMaskImageKey: placedMask
        ])?.outputImage else {
            return baseImage
        }
        return blended.cropped(to: extent)
    }
    
    // MARK: - 隐私遮挡（柔焦模糊 / 像素马赛克）
    private func applyFacePrivacyMask(to baseImage: CIImage, targetBox: CGRect, isMosaic: Bool, intensity: Double, extent: CGRect) -> CIImage {
        let expanded = targetBox.insetBy(dx: -targetBox.width * 0.12, dy: -targetBox.height * 0.14).intersection(extent)
        let effectImage: CIImage?
        if isMosaic {
            effectImage = CIFilter(name: "CIPixellate", parameters: [
                kCIInputImageKey: baseImage,
                kCIInputScaleKey: max(12.0, Float(expanded.width * 0.08 * CGFloat(intensity)))
            ])?.outputImage?.cropped(to: extent)
        } else {
            effectImage = CIFilter(name: "CIGaussianBlur", parameters: [
                kCIInputImageKey: baseImage,
                kCIInputRadiusKey: max(10.0, Float(32.0 * intensity))
            ])?.outputImage?.cropped(to: extent)
        }
        guard let filtered = effectImage else { return baseImage }
        
        let radius = max(expanded.width, expanded.height) * 0.55
        guard let mask = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: expanded.midX, y: expanded.midY),
            "inputRadius0": radius * 0.65,
            "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: extent) else { return baseImage }
        
        return CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: filtered,
            kCIInputBackgroundImageKey: baseImage,
            kCIInputMaskImageKey: mask
        ])?.outputImage?.cropped(to: extent) ?? baseImage
    }
    
    private func applyBump(to image: CIImage, center: CGPoint, radius: Float, scale: Float, extent: CGRect) -> CIImage {
        let bump = CIFilter.bumpDistortion()
        bump.inputImage = image
        bump.center = center
        bump.radius = max(20, radius)
        bump.scale = scale
        return bump.outputImage?.cropped(to: extent) ?? image
    }
    
    // MARK: - 实时人脸检测 + EMA 平滑滤波（消除抖动）
    private func detectLiveFace(in pixelBuffer: CVPixelBuffer, imageSize: CGSize) {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([request])
        
        guard let face = request.results?.first else {
            stateLock.lock()
            missedFaceFrames += 1
            if missedFaceFrames > 8 { smoothFaceBox = nil }
            stateLock.unlock()
            return
        }
        
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(imageSize.width), Int(imageSize.height))
        var lEye: CGPoint?
        var rEye: CGPoint?
        var roll: CGFloat = 0
        
        if let landmarks = face.landmarks {
            if let lPts = landmarks.leftEye?.normalizedPoints, !lPts.isEmpty {
                let avg = averagePoint(lPts)
                lEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            if let rPts = landmarks.rightEye?.normalizedPoints, !rPts.isEmpty {
                let avg = averagePoint(rPts)
                rEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            if let le = lEye, let re = rEye {
                roll = atan2(re.y - le.y, re.x - le.x)
            }
        }
        
        let lCheek = CGPoint(x: box.minX + box.width * 0.12, y: box.minY + box.height * 0.30)
        let rCheek = CGPoint(x: box.maxX - box.width * 0.12, y: box.minY + box.height * 0.30)
        
        let alpha: CGFloat = 0.45 // 平滑系数：兼顾跟手与防抖
        stateLock.lock()
        missedFaceFrames = 0
        if let prev = smoothFaceBox {
            smoothFaceBox = CGRect(
                x: prev.origin.x + (box.origin.x - prev.origin.x) * alpha,
                y: prev.origin.y + (box.origin.y - prev.origin.y) * alpha,
                width: prev.width + (box.width - prev.width) * alpha,
                height: prev.height + (box.height - prev.height) * alpha
            )
            smoothRollAngle = smoothRollAngle + (roll - smoothRollAngle) * alpha
        } else {
            smoothFaceBox = box
            smoothRollAngle = roll
        }
        smoothLeftEye = lerpPoint(smoothLeftEye, lEye, alpha)
        smoothRightEye = lerpPoint(smoothRightEye, rEye, alpha)
        smoothLeftCheek = lerpPoint(smoothLeftCheek, lCheek, alpha)
        smoothRightCheek = lerpPoint(smoothRightCheek, rCheek, alpha)
        stateLock.unlock()
    }
    
    private func lerpPoint(_ prev: CGPoint?, _ next: CGPoint?, _ a: CGFloat) -> CGPoint? {
        guard let n = next else { return prev }
        guard let p = prev else { return n }
        return CGPoint(x: p.x + (n.x - p.x) * a, y: p.y + (n.y - p.y) * a)
    }
    
    private func averagePoint(_ points: [CGPoint]) -> CGPoint {
        var sx: CGFloat = 0, sy: CGFloat = 0
        for p in points { sx += p.x; sy += p.y }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
    }
    
    private func computeAverageLuma(of image: CIImage) -> CGFloat {
        guard image.extent.width > 2 && image.extent.height > 2,
              let avgFilter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: image,
                kCIInputExtentKey: CIVector(cgRect: image.extent)
              ])?.outputImage else { return 0.5 }
        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(avgFilter, toBitmap: &bitmap, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let r = CGFloat(bitmap[0]) / 255.0
        let g = CGFloat(bitmap[1]) / 255.0
        let b = CGFloat(bitmap[2]) / 255.0
        return 0.299 * r + 0.587 * g + 0.114 * b
    }
    
    private func fixOrientation(_ img: UIImage) -> UIImage {
        if img.imageOrientation == .up { return img }
        UIGraphicsBeginImageContextWithOptions(img.size, false, img.scale)
        img.draw(in: CGRect(origin: .zero, size: img.size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? img
        UIGraphicsEndImageContext()
        return normalized
    }
    
    private func renderToPixelBuffer(ciImage: CIImage, width: Int, height: Int) -> CVPixelBuffer? {
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            poolWidth = width
            poolHeight = height
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pixelBufferPool)
        }
        guard let pool = pixelBufferPool else { return nil }
        var outBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
        guard let buffer = outBuffer else { return nil }
        ciContext.render(ciImage, to: buffer)
        return buffer
    }
}
