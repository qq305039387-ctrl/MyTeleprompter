import SwiftUI
import MetalKit
import CoreImage

struct CameraPreview: UIViewRepresentable {
    @ObservedObject var engine: TeleprompterEngine
    
    func makeUIView(context: Context) -> MetalPreviewView {
        let view = MetalPreviewView(ciContext: engine.beautyEngine.ciContext)
        engine.metalPreviewView = view
        return view
    }
    
    func updateUIView(_ uiView: MetalPreviewView, context: Context) {
        engine.metalPreviewView = uiView
    }
}

class MetalPreviewView: MTKView, MTKViewDelegate {
    private let ciContext: CIContext
    private let commandQueue: MTLCommandQueue?
    private var currentImage: CIImage?
    private let lock = NSLock()
    
    init(ciContext: CIContext) {
        let device = MTLCreateSystemDefaultDevice()
        self.ciContext = ciContext
        self.commandQueue = device?.makeCommandQueue()
        super.init(frame: .zero, device: device)
        self.framebufferOnly = false
        self.isPaused = true
        self.enableSetNeedsDisplay = false
        self.delegate = self
        self.contentMode = .scaleAspectFill
        self.backgroundColor = .black
    }
    
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func update(image: CIImage) {
        lock.lock()
        self.currentImage = image
        lock.unlock()
        DispatchQueue.main.async {
            self.draw()
        }
    }
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    
    func draw(in view: MTKView) {
        lock.lock()
        guard let image = currentImage else {
            lock.unlock()
            return
        }
        lock.unlock()
        
        guard let drawable = currentDrawable,
              let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        
        let drawableSize = view.drawableSize
        guard drawableSize.width > 0 && drawableSize.height > 0 else { return }
        
        let scaleX = drawableSize.width / image.extent.width
        let scaleY = drawableSize.height / image.extent.height
        let scale = max(scaleX, scaleY)
        let scaledImage = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let tx = (drawableSize.width - scaledImage.extent.width) / 2.0 - scaledImage.extent.origin.x
        let ty = (drawableSize.height - scaledImage.extent.height) / 2.0 - scaledImage.extent.origin.y
        let finalImage = scaledImage.transformed(by: CGAffineTransform(translationX: tx, y: ty))
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        ciContext.render(
            finalImage,
            to: drawable.texture,
            commandBuffer: commandBuffer,
            bounds: CGRect(origin: .zero, size: drawableSize),
            colorSpace: colorSpace
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
