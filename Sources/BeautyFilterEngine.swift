import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import Metal
import UIKit
import AVFoundation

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
            guard let cgImage = normalized.cgImage else { DispatchQueue.main.async { completion(false, "无法读取照片") }; return }
            let ciImage = CIImage(cgImage: cgImage); let extent = ciImage.extent
            let request = VNDetectFaceLandmarksRequest()
            try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
            guard let face = request.results?.first else { DispatchQueue.main.async { completion(false, "照片中未检测到清晰正脸") }; return }
            
            let box = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
            let expanded = box.insetBy(dx: -box.width * 0.14, dy: -box.height * 0.14).intersection(extent)
            let cropped = ciImage.cropped(to: expanded).transformed(by: CGAffineTransform(translationX: -expanded.minX, y: -expanded.minY))
            
            var roll: CGFloat = 0
            if let lm = face.landmarks, let lPts = lm.leftEye?.normalizedPoints, !lPts.isEmpty, let rPts = lm.rightEye?.normalizedPoints, !rPts.isEmpty {
                let lAvg = self.averagePoint(lPts); let rAvg = self.averagePoint(rPts)
                let lPos = CGPoint(x: box.minX + lAvg.x * box.width, y: box.minY + lAvg.y * box.height)
                let rPos = CGPoint(x: box.minX + rAvg.x * box.width, y: box.minY + rAvg.y * box.height)
                roll = atan2(rPos.y - lPos.y, rPos.x - lPos.x)
            }
            let avgLuma = self.computeAverageLuma(of: cropped)
            self.stateLock.lock()
            self.sourceFaceCropped = cropped; self.sourceFaceRoll = roll; self.sourceFaceLuma = avgLuma
            self.stateLock.unlock()
            DispatchQueue.main.async { completion(true, "已加载目标人脸") }
        }
    }
    
    var hasSourceFace: Bool { stateLock.lock(); defer { stateLock.unlock() }; return sourceFaceCropped != nil }
    
    func process(pixelBuffer: CVPixelBuffer, beauty: BeautySettings, faceSwap: FaceSwapSettings) -> (CIImage, CVPixelBuffer) {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard beauty.isEnabled || faceSwap.isEnabled else { return (image, pixelBuffer) }
        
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
        let faceBox = smoothFaceBox; let rollAngle = smoothRollAngle
        let leftEye = smoothLeftEye; let rightEye = smoothRightEye
        let leftCheek = smoothLeftCheek; let rightCheek = smoothRightCheek
        let srcFace = sourceFaceCropped; let srcRoll = sourceFaceRoll; let srcLuma = sourceFaceLuma
        stateLock.unlock()
        
        let skinMask = makeSoftFaceMask(faceBox: faceBox, extent: extent)
        
        if beauty.smooth > 0.01 {
            let noise = CIFilter.noiseReduction()
            noise.inputImage = image
            noise.noiseLevel = Float(0.015 + beauty.smooth * 0.045)
            noise.sharpness = Float(max(0.28, 0.55 - beauty.smooth * 0.22))
            if let denoised = noise.outputImage?.cropped(to: extent) {
                let strengthMask = scaleMaskAlpha(skinMask, alpha: CGFloat(min(0.88, 0.25 + beauty.smooth * 0.65)))
                if let blended = blend(foreground: denoised, background: image, mask: strengthMask, extent: extent) { image = blended }
            }
        }
        
        if beauty.whiten > 0.01 {
            let toneCurve = CIFilter.toneCurve()
            toneCurve.inputImage = image
            let lift = CGFloat(beauty.whiten * 0.085)
            toneCurve.point0 = CGPoint(x: 0.0, y: 0.0)
            toneCurve.point1 = CGPoint(x: 0.25, y: min(0.35, 0.25 + lift * 0.65))
            toneCurve.point2 = CGPoint(x: 0.50, y: min(0.64, 0.50 + lift))
            toneCurve.point3 = CGPoint(x: 0.78, y: min(0.88, 0.78 + lift * 0.55))
            toneCurve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let lifted = toneCurve.outputImage?.cropped(to: extent) {
                let shadow = CIFilter.highlightShadowAdjust()
                shadow.inputImage = lifted; shadow.shadowAmount = Float(beauty.whiten * 0.16); shadow.highlightAmount = 1.0
                let brightLayer = shadow.outputImage?.cropped(to: extent) ?? lifted
                if let out = blend(foreground: brightLayer, background: image, mask: scaleMaskAlpha(skinMask, alpha: 0.85), extent: extent) { image = out }
            }
        }
        
        if beauty.rosy > 0.01 {
            let warm = CIFilter.colorMatrix(); warm.inputImage = image
            let boost = CGFloat(beauty.rosy * 0.042)
            warm.rVector = CIVector(x: 1.0 + boost, y: 0, z: 0, w: 0)
            warm.gVector = CIVector(x: 0, y: 1.0 + boost * 0.15, z: 0, w: 0)
            warm.bVector = CIVector(x: 0, y: 0, z: 1.0 - boost * 0.12, w: 0)
            warm.biasVector = CIVector(x: boost * 0.18, y: 0, z: 0, w: 0)
            if let rosyLayer = warm.outputImage?.cropped(to: extent),
               let out = blend(foreground: rosyLayer, background: image, mask: scaleMaskAlpha(skinMask, alpha: 0.78), extent: extent) { image = out }
        }
        
        if beauty.sharpen > 0.01 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = image; sharpen.sharpness = Float(beauty.sharpen * 0.42); sharpen.radius = 1.4
            if let sharpOut = sharpen.outputImage?.cropped(to: extent) { image = sharpOut }
        }
        
        if let box = faceBox {
            if beauty.bigEyes > 0.01 {
                let eyeRadius = Float(box.width * 0.17); let eyeScale = Float(beauty.bigEyes * 0.16)
                if let le = leftEye { image = applyBump(to: image, center: le, radius: eyeRadius, scale: eyeScale, extent: extent) }
                if let re = rightEye { image = applyBump(to: image, center: re, radius: eyeRadius, scale: eyeScale, extent: extent) }
            }
            if beauty.slimFace > 0.01 {
                let cheekRadius = Float(box.width * 0.34); let slimScale = -Float(beauty.slimFace * 0.14)
                if let lc = leftCheek { image = applyBump(to: image, center: lc, radius: cheekRadius, scale: slimScale, extent: extent) }
                if let rc = rightCheek { image = applyBump(to: image, center: rc, radius: cheekRadius, scale: slimScale, extent: extent) }
            }
            switch faceSwap.mode {
            case .off: break
            case .photoSwap:
                if let src = srcFace {
                    image = applyPhotoFaceSwap(to: image, sourceFace: src, sourceRoll: srcRoll, sourceLuma: srcLuma, targetBox: box, targetRoll: rollAngle, settings: faceSwap, extent: extent)
                }
            case .faceBlur: image = applyFacePrivacyMask(to: image, targetBox: box, isMosaic: false, intensity: faceSwap.maskIntensity, extent: extent)
            case .mosaic: image = applyFacePrivacyMask(to: image, targetBox: box, isMosaic: true, intensity: faceSwap.maskIntensity, extent: extent)
            }
        }
        
        let finalImage = image.cropped(to: extent)
        if let outBuffer = renderToPixelBuffer(ciImage: finalImage, width: Int(extent.width), height: Int(extent.height)) {
            return (finalImage, outBuffer)
        }
        return (finalImage, pixelBuffer)
    }
    
    private func makeSoftFaceMask(faceBox: CGRect?, extent: CGRect) -> CIImage {
        let center: CGPoint; let radius: CGFloat
        if let box = faceBox {
            center = CGPoint(x: box.midX, y: box.midY - box.height * 0.06)
            radius = max(box.width, box.height) * 0.78
        } else {
            center = CGPoint(x: extent.midX, y: extent.midY)
            radius = min(extent.width, extent.height) * 0.38
        }
        return CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: center.x, y: center.y), "inputRadius0": radius * 0.45, "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1), "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: extent) ?? CIImage(color: .white).cropped(to: extent)
    }
    
    private func scaleMaskAlpha(_ mask: CIImage, alpha: CGFloat) -> CIImage {
        let m = CIFilter.colorMatrix(); m.inputImage = mask; m.aVector = CIVector(x: 0, y: 0, z: 0, w: alpha)
        return m.outputImage ?? mask
    }
    
    private func blend(foreground: CIImage, background: CIImage, mask: CIImage, extent: CGRect) -> CIImage? {
        CIFilter(name: "CIBlendWithMask", parameters: [kCIInputImageKey: foreground, kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: mask])?.outputImage?.cropped(to: extent)
    }
    
    private func applyPhotoFaceSwap(to baseImage: CIImage, sourceFace: CIImage, sourceRoll: CGFloat, sourceLuma: CGFloat, targetBox: CGRect, targetRoll: CGFloat, settings: FaceSwapSettings, extent: CGRect) -> CIImage {
        let srcSize = sourceFace.extent.size
        guard srcSize.width > 10 && srcSize.height > 10 else { return baseImage }
        var adjustedFace = sourceFace
        if settings.colorMatch > 0.05 {
            let liveLuma = computeAverageLuma(of: baseImage.cropped(to: targetBox.intersection(extent)))
            let expFilter = CIFilter.exposureAdjust(); expFilter.inputImage = adjustedFace
            expFilter.ev = max(-0.7, min(0.7, Float((liveLuma - sourceLuma) * CGFloat(settings.colorMatch) * 1.4)))
            if let out = expFilter.outputImage { adjustedFace = out }
        }
        let radius = min(srcSize.width, srcSize.height) * 0.48
        guard let radial = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: srcSize.width * 0.5, y: srcSize.height * 0.5),
            "inputRadius0": radius * CGFloat(max(0.15, 1.0 - settings.feather)), "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(settings.opacity)),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage?.cropped(to: sourceFace.extent) else { return baseImage }
        
        let sx = (targetBox.width * CGFloat(settings.scaleAdjust)) / srcSize.width
        let sy = (targetBox.height * CGFloat(settings.scaleAdjust)) / srcSize.height
        let center = CGPoint(x: targetBox.midX, y: targetBox.midY + targetBox.height * CGFloat(settings.verticalOffset))
        var t = CGAffineTransform(translationX: -srcSize.width * 0.5, y: -srcSize.height * 0.5)
        t = t.concatenating(CGAffineTransform(scaleX: sx, y: sy))
        t = t.concatenating(CGAffineTransform(rotationAngle: targetRoll - sourceRoll))
        t = t.concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        return blend(foreground: adjustedFace.transformed(by: t), background: baseImage, mask: radial.transformed(by: t), extent: extent) ?? baseImage
    }
    
    private func applyFacePrivacyMask(to baseImage: CIImage, targetBox: CGRect, isMosaic: Bool, intensity: Double, extent: CGRect) -> CIImage {
        let expanded = targetBox.insetBy(dx: -targetBox.width * 0.12, dy: -targetBox.height * 0.14).intersection(extent)
        let effectImage = isMosaic
            ? CIFilter(name: "CIPixellate", parameters: [kCIInputImageKey: baseImage, kCIInputScaleKey: max(12.0, Float(expanded.width * 0.08 * CGFloat(intensity)))])?.outputImage?.cropped(to: extent)
            : CIFilter(name: "CIGaussianBlur", parameters: [kCIInputImageKey: baseImage, kCIInputRadiusKey: max(10.0, Float(32.0 * intensity))])?.outputImage?.cropped(to: extent)
        guard let filtered = effectImage else { return baseImage }
        let radius = max(expanded.width, expanded.height) * 0.55
        guard let mask = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: expanded.midX, y: expanded.midY), "inputRadius0": radius * 0.65, "inputRadius1": radius,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1), "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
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
            stateLock.lock(); missedFaceFrames += 1; if missedFaceFrames > 10 { smoothFaceBox = nil }; stateLock.unlock(); return
        }
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(imageSize.width), Int(imageSize.height))
        var lEye: CGPoint?; var rEye: CGPoint?; var roll: CGFloat = 0
        if let lm = face.landmarks {
            if let lPts = lm.leftEye?.normalizedPoints, !lPts.isEmpty { let a = averagePoint(lPts); lEye = CGPoint(x: box.minX + a.x * box.width, y: box.minY + a.y * box.height) }
            if let rPts = lm.rightEye?.normalizedPoints, !rPts.isEmpty { let a = averagePoint(rPts); rEye = CGPoint(x: box.minX + a.x * box.width, y: box.minY + a.y * box.height) }
            if let le = lEye, let re = rEye { roll = atan2(re.y - le.y, re.x - le.x) }
        }
        let lCheek = CGPoint(x: box.minX + box.width * 0.14, y: box.minY + box.height * 0.28)
        let rCheek = CGPoint(x: box.maxX - box.width * 0.14, y: box.minY + box.height * 0.28)
        let a: CGFloat = 0.42
        stateLock.lock(); missedFaceFrames = 0
        if let p = smoothFaceBox {
            smoothFaceBox = CGRect(x: p.origin.x + (box.origin.x - p.origin.x) * a, y: p.origin.y + (box.origin.y - p.origin.y) * a, width: p.width + (box.width - p.width) * a, height: p.height + (box.height - p.height) * a)
            smoothRollAngle += (roll - smoothRollAngle) * a
        } else { smoothFaceBox = box; smoothRollAngle = roll }
        smoothLeftEye = lerpPoint(smoothLeftEye, lEye, a); smoothRightEye = lerpPoint(smoothRightEye, rEye, a)
        smoothLeftCheek = lerpPoint(smoothLeftCheek, lCheek, a); smoothRightCheek = lerpPoint(smoothRightCheek, rCheek, a)
        stateLock.unlock()
    }
    
    private func lerpPoint(_ prev: CGPoint?, _ next: CGPoint?, _ a: CGFloat) -> CGPoint? {
        guard let n = next else { return prev }; guard let p = prev else { return n }
        return CGPoint(x: p.x + (n.x - p.x) * a, y: p.y + (n.y - p.y) * a)
    }
    private func averagePoint(_ pts: [CGPoint]) -> CGPoint {
        var sx: CGFloat = 0, sy: CGFloat = 0; for p in pts { sx += p.x; sy += p.y }
        return CGPoint(x: sx / CGFloat(pts.count), y: sy / CGFloat(pts.count))
    }
    private func computeAverageLuma(of image: CIImage) -> CGFloat {
        guard image.extent.width > 2 && image.extent.height > 2,
              let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)])?.outputImage else { return 0.5 }
        var bmp = [UInt8](repeating: 0, count: 4)
        ciContext.render(avg, toBitmap: &bmp, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return 0.299 * CGFloat(bmp[0]) / 255.0 + 0.587 * CGFloat(bmp[1]) / 255.0 + 0.114 * CGFloat(bmp[2]) / 255.0
    }
    private func fixOrientation(_ img: UIImage) -> UIImage {
        if img.imageOrientation == .up { return img }
        UIGraphicsBeginImageContextWithOptions(img.size, false, img.scale)
        img.draw(in: CGRect(origin: .zero, size: img.size))
        let n = UIGraphicsGetImageFromCurrentImageContext() ?? img
        UIGraphicsEndImageContext(); return n
    }
    private func renderToPixelBuffer(ciImage: CIImage, width: Int, height: Int) -> CVPixelBuffer? {
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            poolWidth = width; poolHeight = height
            let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pixelBufferPool)
        }
        guard let pool = pixelBufferPool else { return nil }
        var outBuffer: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
        guard let buffer = outBuffer else { return nil }
        ciContext.render(ciImage, to: buffer); return buffer
    }
}
