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
    func updateUIView(_ uiView: MetalPreviewView, context: Context) { engine.metalPreviewView = uiView }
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
        self.framebufferOnly = false; self.isPaused = true; self.enableSetNeedsDisplay = false
        self.delegate = self; self.contentMode = .scaleAspectFill; self.backgroundColor = .black
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    
    func update(image: CIImage) {
        guard self.device != nil else { return }
        lock.lock(); self.currentImage = image; lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.bounds.width > 0, self.bounds.height > 0 else { return }
            self.draw()
        }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        lock.lock()
        guard let image = currentImage else { lock.unlock(); return }
        lock.unlock()
        guard let drawable = currentDrawable, let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        let drawableSize = view.drawableSize
        guard drawableSize.width > 0 && drawableSize.height > 0 && image.extent.width > 0 && image.extent.height > 0 else { return }
        let scale = max(drawableSize.width / image.extent.width, drawableSize.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let tx = (drawableSize.width - scaled.extent.width) / 2.0 - scaled.extent.origin.x
        let ty = (drawableSize.height - scaled.extent.height) / 2.0 - scaled.extent.origin.y
        let finalImage = scaled.transformed(by: CGAffineTransform(translationX: tx, y: ty))
        ciContext.render(finalImage, to: drawable.texture, commandBuffer: commandBuffer, bounds: CGRect(origin: .zero, size: drawableSize), colorSpace: CGColorSpaceCreateDeviceRGB())
        commandBuffer.present(drawable); commandBuffer.commit()
    }
}
