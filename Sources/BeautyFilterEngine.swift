import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import Metal
import AVFoundation

class BeautyFilterEngine {
    let ciContext: CIContext
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0
    
    private var frameCounter: Int = 0
    private var lastFaceBox: CGRect?
    private var lastLeftEye: CGPoint?
    private var lastRightEye: CGPoint?
    private var lastLeftCheek: CGPoint?
    private var lastRightCheek: CGPoint?
    private let visionQueue = DispatchQueue(label: "com.myteleprompter.vision", qos: .userInitiated)
    private var isDetectingFace = false
    
    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        } else {
            self.ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }
    }
    
    func process(pixelBuffer: CVPixelBuffer, settings: BeautySettings) -> (CIImage, CVPixelBuffer) {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        
        guard settings.isEnabled else {
            return (image, pixelBuffer)
        }
        
        frameCounter += 1
        if (settings.slimFace > 0.01 || settings.bigEyes > 0.01), frameCounter % 3 == 0, !isDetectingFace {
            isDetectingFace = true
            let bufferCopy = pixelBuffer
            visionQueue.async { [weak self] in
                self?.detectFace(in: bufferCopy, imageSize: extent.size)
                self?.isDetectingFace = false
            }
        }
        
        if settings.smooth > 0.01 {
            let noiseFilter = CIFilter.noiseReduction()
            noiseFilter.inputImage = image
            noiseFilter.noiseLevel = Float(0.02 + settings.smooth * 0.08)
            noiseFilter.sharpness = Float(max(0.15, 0.55 - settings.smooth * 0.35))
            if let smoothed = noiseFilter.outputImage {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = smoothed
                blur.radius = Float(settings.smooth * 2.2)
                if let blurred = blur.outputImage?.cropped(to: extent) {
                    let blend = CIFilter.sourceOverCompositing()
                    let alphaFilter = CIFilter.colorMatrix()
                    alphaFilter.inputImage = blurred
                    alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(settings.smooth * 0.38))
                    if let softLayer = alphaFilter.outputImage {
                        blend.inputImage = softLayer
                        blend.backgroundImage = smoothed
                        if let out = blend.outputImage?.cropped(to: extent) {
                            image = out
                        }
                    }
                } else {
                    image = smoothed.cropped(to: extent)
                }
            }
        }
        
        if settings.whiten > 0.01 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = image
            exposure.ev = Float(settings.whiten * 0.42)
            if let exposed = exposure.outputImage {
                let controls = CIFilter.colorControls()
                controls.inputImage = exposed
                controls.brightness = Float(settings.whiten * 0.04)
                controls.contrast = Float(1.0 + settings.whiten * 0.04)
                if let out = controls.outputImage { image = out }
            }
        }
        
        if settings.rosy > 0.01 {
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = image
            let rBoost = CGFloat(settings.rosy * 0.06)
            matrix.rVector = CIVector(x: 1.0 + rBoost, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: 1.0 + rBoost * 0.25, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: 1.0 - rBoost * 0.15, w: 0)
            matrix.biasVector = CIVector(x: rBoost * 0.3, y: 0, z: 0, w: 0)
            if let out = matrix.outputImage { image = out }
        }
        
        if settings.bigEyes > 0.01, let faceBox = lastFaceBox {
            let eyeRadius = Float(faceBox.width * 0.22)
            let eyeScale = Float(settings.bigEyes * 0.28)
            if let leftEye = lastLeftEye {
                image = applyBump(to: image, center: leftEye, radius: eyeRadius, scale: eyeScale, extent: extent)
            }
            if let rightEye = lastRightEye {
                image = applyBump(to: image, center: rightEye, radius: eyeRadius, scale: eyeScale, extent: extent)
            }
        }
        
        if settings.slimFace > 0.01, let faceBox = lastFaceBox {
            let cheekRadius = Float(faceBox.width * 0.42)
            let slimScale = -Float(settings.slimFace * 0.24)
            if let leftCheek = lastLeftCheek {
                image = applyBump(to: image, center: leftCheek, radius: cheekRadius, scale: slimScale, extent: extent)
            }
            if let rightCheek = lastRightCheek {
                image = applyBump(to: image, center: rightCheek, radius: cheekRadius, scale: slimScale, extent: extent)
            }
        }
        
        let finalImage = image.cropped(to: extent)
        if let outBuffer = renderToPixelBuffer(ciImage: finalImage, width: Int(extent.width), height: Int(extent.height)) {
            return (finalImage, outBuffer)
        }
        return (finalImage, pixelBuffer)
    }
    
    private func applyBump(to image: CIImage, center: CGPoint, radius: Float, scale: Float, extent: CGRect) -> CIImage {
        let bump = CIFilter.bumpDistortion()
        bump.inputImage = image
        bump.center = center
        bump.radius = max(20, radius)
        bump.scale = scale
        return bump.outputImage?.cropped(to: extent) ?? image
    }
    
    private func detectFace(in pixelBuffer: CVPixelBuffer, imageSize: CGSize) {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([request])
        
        guard let face = request.results?.first else {
            lastFaceBox = nil
            return
        }
        
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(imageSize.width), Int(imageSize.height))
        lastFaceBox = box
        
        if let landmarks = face.landmarks {
            if let leftEyePts = landmarks.leftEye?.normalizedPoints, !leftEyePts.isEmpty {
                let avg = averagePoint(leftEyePts)
                lastLeftEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            if let rightEyePts = landmarks.rightEye?.normalizedPoints, !rightEyePts.isEmpty {
                let avg = averagePoint(rightEyePts)
                lastRightEye = CGPoint(x: box.minX + avg.x * box.width, y: box.minY + avg.y * box.height)
            }
            lastLeftCheek = CGPoint(x: box.minX + box.width * 0.12, y: box.minY + box.height * 0.30)
            lastRightCheek = CGPoint(x: box.maxX - box.width * 0.12, y: box.minY + box.height * 0.30)
        }
    }
    
    private func averagePoint(_ points: [CGPoint]) -> CGPoint {
        var sx: CGFloat = 0, sy: CGFloat = 0
        for p in points { sx += p.x; sy += p.y }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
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
