import SwiftUI
import AVFoundation
import UIKit

/// 100% 苹果原生相机预览层（AVCaptureVideoPreviewLayer），零 Metal 渲染开销、支持双指捏合变焦与横竖屏自适应
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onPinchZoom: ((CGFloat, Bool) -> Void)? = nil
    
    func makeUIView(context: Context) -> NativeCameraPreviewUIView {
        let view = NativeCameraPreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)
        return view
    }
    
    func updateUIView(_ uiView: NativeCameraPreviewUIView, context: Context) {
        context.coordinator.onPinchZoom = onPinchZoom
        uiView.updateVideoOrientation()
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onPinchZoom: onPinchZoom)
    }
    
    class Coordinator: NSObject {
        var onPinchZoom: ((CGFloat, Bool) -> Void)?
        init(onPinchZoom: ((CGFloat, Bool) -> Void)?) { self.onPinchZoom = onPinchZoom }
        
        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                onPinchZoom?(1.0, true)
            case .changed:
                onPinchZoom?(gesture.scale, false)
            default:
                break
            }
        }
    }
}

class NativeCameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
        updateVideoOrientation()
    }
    
    func updateVideoOrientation() {
        guard let connection = previewLayer.connection, connection.isVideoOrientationSupported else { return }
        guard let scene = window?.windowScene else { return }
        switch scene.interfaceOrientation {
        case .portrait: connection.videoOrientation = .portrait
        case .landscapeLeft: connection.videoOrientation = .landscapeLeft
        case .landscapeRight: connection.videoOrientation = .landscapeRight
        case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
        default: break
        }
    }
}
