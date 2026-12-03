import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import Metal
import UIKit
import AVFoundation

/// v7.0 自然质感美颜 + 换脸引擎：
/// 核心改进（彻底告别“假白/糊脸/塑料感”）：
/// 1. 人脸分区遮罩：磨皮、提亮、气色红润仅通过羽化椭圆作用于面部/颈部皮肤，背景、头发、衣物 100% 保持原片清晰。
/// 2. 肤质纹理保留：放弃全图高斯模糊，改用轻度降噪 + 五官微锐化（CISharpenLuminance），柔化痘印毛孔同时保持眉眼清晰。
/// 3. 曲线打光提亮：放弃线性过曝，改用 CIToneCurve 锚定黑场与高光，仅提亮肤色中间调，呈现影棚柔光箱质感。
/// 4. 克制微整形：收窄瘦脸/大眼作用半径与上限，避免背景边缘拉扯变形。
class BeautyFilterEngine {
    let ciContext: CIContext
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0
    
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
    
    private var sourceFaceCropped: CIImage?
    private var sourceFaceRoll: CGFloat = 0
    private var sourceFaceLuma: CGFloat = 0.55
    
    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        } else {
            self.ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }
    }
    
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
            try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
            guard let face = request.results?.first else {
                DispatchQueue.main.async { completion(false, "照片中未检测到清晰正脸") }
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
            
            DispatchQueue.main.async { completion(true, "已加载目标人脸") }
        }
    }
    
    var hasSourceFace: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return sourceFaceCropped != nil
    }
    
    func process(pixelBuffer: CVPixelBuffer, beauty: BeautySettings, faceSwap: FaceSwapSettings) -> (CIImage, CVPixelBuffer) {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        
        guard beauty.isEnabled || faceSwap.isEnabled else {
            return (image, pixelBuffer)
        }
        
        // 只要开启美颜或换脸，就进行轻量人脸追踪（用于精准分区美颜，不污染背景）
        frameCounter += 1
        let thermal = ProcessInfo.processInfo.thermalState
        let detectInterval = (thermal == .serious || thermal == .critical) ? 4 : 2
        if frameCounter % detectInterval == 0, !isDetectingFace {
            isDetectingFace = true
            let bufferCopy = pixelBuffer
            visionQueue.async { [weak self] in
                self?.detectLiveFace(in: bufferCopy, imageSize: extent.size)
                self?.isDetectingFace = false
            }
        }
        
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
        
        // 构建柔和的人脸+颈部区域羽化遮罩（未检测到人脸时自动回退为柔和中央区域，不闪烁）
        let skinMask = makeSoftFaceMask(faceBox: faceBox, extent: extent)
        
        // ========== 1. 自然分区磨皮（保留纹理，绝不产生雾蒙蒙光晕） ==========
        if beauty.smooth > 0.01 {
            let noise = CIFilter.noiseReduction()
            noise.inputImage = image
            // 仅柔化皮肤高频噪点与细纹，保持边缘锐度
            noise.noiseLevel = Float(0.015 + beauty.smooth * 0.045)
            noise.sharpness = Float(max(0.28, 0.55 - beauty.smooth * 0.22))
            if let denoised = noise.outputImage?.cropped(to: extent) {
                // 使用人脸遮罩与原图混合，背景与衣物 100% 保持原片锐利
                let strengthMask = scaleMaskAlpha(skinMask, alpha: CGFloat(min(0.88, 0.25 + beauty.smooth * 0.65)))
                if let blended = blend(foreground: denoised, background: image, mask: strengthMask, extent: extent) {
                    image = blended
                }
            }
        }
        
        // ========== 2. 影棚曲线提亮美白（保护高光不过曝、黑场不发灰） ==========
        if beauty.whiten > 0.01 {
            let toneCurve = CIFilter.toneCurve()
            toneCurve.inputImage = image
            let lift = CGFloat(beauty.whiten * 0.085) // 克制提亮中间调
            toneCurve.point0 = CGPoint(x: 0.0, y: 0.0)
            toneCurve.point1 = CGPoint(x: 0.25, y: min(0.35, 0.25 + lift * 0.65))
            toneCurve.point2 = CGPoint(x: 0.50, y: min(0.64, 0.50 + lift))
            toneCurve.point3 = CGPoint(x: 0.78, y: min(0.88, 0.78 + lift * 0.55))
            toneCurve.point4 = CGPoint(x: 1.0, y: 1.0)
            
            if let lifted = toneCurve.outputImage?.cropped(to: extent) {
                // 略微降低暗沉阴影，增加皮肤通透感
                let shadow = CIFilter.highlightShadowAdjust()
                shadow.inputImage = lifted
                shadow.shadowAmount = Float(beauty.whiten * 0.16)
                shadow.highlightAmount = 1.0
                let brightLayer = shadow.outputImage?.cropped(to: extent) ?? lifted
                
                // 75% 作用于面部、25% 轻度融合全局光线，避免“白面具”割裂感
                let faceBrightMask = scaleMaskAlpha(skinMask, alpha: 0.85)
                if let out = blend(foreground: brightLayer, background: image, mask: faceBrightMask, extent: extent) {
                    image = out
                }
            }
        }
        
        // ========== 3. 面部自然好气色（仅作用于人脸遮罩内，不染红背景墙） ==========
        if beauty.rosy > 0.01 {
            let warm = CIFilter.colorMatrix()
            warm.inputImage = image
            let boost = CGFloat(beauty.rosy * 0.042)
            warm.rVector = CIVector(x: 1.0 + boost, y: 0, z: 0, w: 0)
            warm.gVector = CIVector(x: 0, y: 1.0 + boost * 0.15, z: 0, w: 0)
            warm.bVector = CIVector(x: 0, y: 0, z: 1.0 - boost * 0.12, w: 0)
            warm.biasVector = CIVector(x: boost * 0.18, y: 0, z: 0, w: 0)
            if let rosyLayer = warm.outputImage?.cropped(to: extent) {
                let rosyMask = scaleMaskAlpha(skinMask, alpha: 0.78)
                if let out = blend(foreground: rosyLayer, background: image, mask: rosyMask, extent: extent) {
                    image = out
                }
            }
        }
        
        // ========== 4. 五官清晰度增强（让眼睛、眉毛、唇线在磨皮后依然立体有神） ==========
        if beauty.sharpen > 0.01 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = image
            sharpen.sharpness = Float(beauty.sharpen * 0.42)
            sharpen.radius = 1.4
            if let sharpOut = sharpen.outputImage?.cropped(to: extent) {
                image = sharpOut
            }
        }
        
        // ========== 5. 克制自然微整形（小半径低形变，不拉扯背景） ==========
        if let box = faceBox {
            if beauty.bigEyes > 0.01 {
                let eyeRadius = Float(box.width * 0.17)
                let eyeScale = Float(beauty.bigEyes * 0.16)
                if let le = leftEye { image = applyBump(to: image, center: le, radius: eyeRadius, scale: eyeScale, extent: extent) }
                if let re = rightEye { image = applyBump(to: image, center: re, radius: eyeRadius, scale: eyeScale, extent: extent) }
            }
            if beauty.slimFace > 0.01 {
                let cheekRadius = Float(box.width * 0.34)
                let slimScale = -Float(beauty.slimFace * 0.14)
                if let lc = leftCheek { image = applyBump(to: image, center: lc, radius: cheekRadius, scale: slimScale, extent: extent) }
                if let rc = rightCheek { image = applyBump(to: image, center: rc, radius: cheekRadius, scale: slimScale, extent: extent) }
            }
            
            // ========== 6. 换脸与隐私遮挡 ==========
            switch faceSwap.mode {
            case .off: break
            case .photoSwap:
                if let src = srcFace {
                    image = applyPhotoFaceSwap(
                        to: image, sourceFace: src, sourceRoll: srcRoll, sourceLuma: srcLuma,
                        targetBox: box, targetRoll: rollAngle, settings: faceSwap, extent: extent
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
    
    // MARK: - 遮罩与混合辅助
    private func makeSoftFaceMask(faceBox: CGRect?, extent: CGRect) -> CIImage {
        let center: CGPoint
        let radius: CGFloat
        if let box = faceBox {
            // 稍微向下延伸以平滑覆盖下颌与颈部衔接处
            center = CGPoint(x: box.midX, y: box.midY - box.height * 0.06)
            radius = max(box.width, box.height) * 0.78
        } else {
            center = CGPoint(x: extent.midX, y: extent.midY)
            radius = min(extent.width, extent.height) * 0.38
        }
        return CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: center.x, y: center.y),
            "inputRadius0": radius * 0.45,
            "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: extent) ?? CIImage(color: .white).cropped(to: extent)
    }
    
    private func scaleMaskAlpha(_ mask: CIImage, alpha: CGFloat) -> CIImage {
        let m = CIFilter.colorMatrix()
        m.inputImage = mask
        m.aVector = CIVector(x: 0, y: 0, z: 0, w: alpha)
        return m.outputImage ?? mask
    }
    
    private func blend(foreground: CIImage, background: CIImage, mask: CIImage, extent: CGRect) -> CIImage? {
        CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: foreground,
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask
        ])?.outputImage?.cropped(to: extent)
    }
    
    private func applyPhotoFaceSwap(
        to baseImage: CIImage, sourceFace: CIImage, sourceRoll: CGFloat, sourceLuma: CGFloat,
        targetBox: CGRect, targetRoll: CGFloat, settings: FaceSwapSettings, extent: CGRect
    ) -> CIImage {
        let srcSize = sourceFace.extent.size
        guard srcSize.width > 10 && srcSize.height > 10 else { return baseImage }
        
        var adjustedFace = sourceFace
        if settings.colorMatch > 0.05 {
            let livePatch = baseImage.cropped(to: targetBox.intersection(extent))
            let liveLuma = computeAverageLuma(of: livePatch)
            let delta = (liveLuma - sourceLuma) * CGFloat(settings.colorMatch) * 1.4
            let expFilter = CIFilter.exposureAdjust()
            expFilter.inputImage = adjustedFace
            expFilter.ev = max(-0.7, min(0.7, Float(delta)))
            if let out = expFilter.outputImage { adjustedFace = out }
        }
        
        let radius = min(srcSize.width, srcSize.height) * 0.48
        let innerRadius = radius * CGFloat(max(0.15, 1.0 - settings.feather))
        guard let radial = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: srcSize.width * 0.5, y: srcSize.height * 0.5),
            "inputRadius0": innerRadius,
            "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(settings.opacity)),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: sourceFace.extent) else { return baseImage }
        
        let scaleX = (targetBox.width * CGFloat(settings.scaleAdjust)) / srcSize.width
        let scaleY = (targetBox.height * CGFloat(settings.scaleAdjust)) / srcSize.height
        let rotDelta = targetRoll - sourceRoll
        let targetCenter = CGPoint(x: targetBox.midX, y: targetBox.midY + targetBox.height * CGFloat(settings.verticalOffset))
        
        var transform = CGAffineTransform(translationX: -srcSize.width * 0.5, y: -srcSize.height * 0.5)
        transform = transform.concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
        transform = transform.concatenating(CGAffineTransform(rotationAngle: rotDelta))
        transform = transform.concatenating(CGAffineTransform(translationX: targetCenter.x, y: targetCenter.y))
        
        return blend(foreground: adjustedFace.transformed(by: transform), background: baseImage, mask: radial.transformed(by: transform), extent: extent) ?? baseImage
    }
    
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
        return blend(foreground: filtered, background: baseImage, mask: mask, extent: extent) ?? baseImage
    }
    
    private func applyBump(to image: CIImage, center: CGPoint, radius: Float, scale: Float, extent: CGRect) -> CIImage {
        let bump = CIFilter.bumpDistortion()
        bump.inputImage = image; bump.center = center; bump.radius = max(18, radius); bump.scale = scale
        return bump.outputImage?.cropped(to: extent) ?? image
    }
    
    private func detectLiveFace(in pixelBuffer: CVPixelBuffer, imageSize: CGSize) {
        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:]).perform([request])
        
        guard let face = request.results?.first else {
            stateLock.lock()
            missedFaceFrames += 1
            if missedFaceFrames > 10 { smoothFaceBox = nil }
            stateLock.unlock()
            return
        }
        
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(imageSize.width), Int(imageSize.height))
        var lEye: CGPoint?; var rEye: CGPoint?; var roll: CGFloat = 0
        
        if let lm = face.landmarks {
            if let lPts = lm.leftEye?.normalizedPoints, !lPts.isEmpty {
                let avg = averagePoint(lPts)
                lEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            if let rPts = lm.rightEye?.normalizedPoints, !rPts.isEmpty {
                let avg = averagePoint(rPts)
                rEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            if let le = lEye, let re = rEye { roll = atan2(re.y - le.y, re.x - le.x) }
        }
        
        let lCheek = CGPoint(x: box.minX + box.width * 0.14, y: box.minY + box.height * 0.28)
        let rCheek = CGPoint(x: box.maxX - box.width * 0.14, y: box.minY + box.height * 0.28)
        
        let alpha: CGFloat = 0.42
        stateLock.lock()
        missedFaceFrames = 0
        if let prev = smoothFaceBox {
            smoothFaceBox = CGRect(
                x: prev.origin.x + (box.origin.x - prev.origin.x) * alpha,
                y: prev.origin.y + (box.origin.y - prev.origin.y) * alpha,
                width: prev.width + (box.width - prev.width) * alpha,
                height: prev.height + (box.height - prev.height) * alpha
            )
            smoothRollAngle += (roll - smoothRollAngle) * alpha
        } else {
            smoothFaceBox = box; smoothRollAngle = roll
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
                kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)
              ])?.outputImage else { return 0.5 }
        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(avgFilter, toBitmap: &bitmap, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return 0.299 * CGFloat(bitmap[0]) / 255.0 + 0.587 * CGFloat(bitmap[1]) / 255.0 + 0.114 * CGFloat(bitmap[2]) / 255.0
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
            poolWidth = width; poolHeight = height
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
