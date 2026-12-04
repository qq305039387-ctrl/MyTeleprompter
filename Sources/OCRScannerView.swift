import SwiftUI
import Vision
import UIKit

/// 离线拍照 / 相册提取文字视图（基于苹果原生 Vision 框架，支持中英文高精度识别）
struct OCRScannerView: View {
    @Environment(\.dismiss) var dismiss
    let onTextExtracted: (String) -> Void
    
    @State private var selectedImage: UIImage? = nil
    @State private var extractedText: String = ""
    @State private var isProcessing: Bool = false
    @State private var showPicker: Bool = false
    @State private var pickerSource: UIImagePickerController.SourceType = .camera
    @State private var errorMessage: String? = nil
    
    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.bg.ignoresSafeArea()
                
                VStack(spacing: 18) {
                    // 顶部拍照 / 相册双入口按钮
                    HStack(spacing: 12) {
                        Button(action: {
                            pickerSource = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
                            showPicker = true
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "camera.viewfinder")
                                    .font(.title3.bold())
                                Text("拍照提字")
                                    .font(.headline.bold())
                            }
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppTheme.accent, in: RoundedRectangle(cornerRadius: 16))
                        }
                        
                        Button(action: {
                            pickerSource = .photoLibrary
                            showPicker = true
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.title3.bold())
                                Text("相册选图")
                                    .font(.headline.bold())
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppTheme.elevatedBg, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.cyberCyan.opacity(0.5), lineWidth: 1))
                        }
                    }
                    
                    // 图片预览缩略条
                    if let img = selectedImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 150)
                            .cornerRadius(14)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.border, lineWidth: 1))
                    }
                    
                    // 识别结果可编辑文本框
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("识别结果（可直接修改）")
                                .font(.caption.bold())
                                .foregroundColor(.gray)
                            Spacer()
                            if isProcessing {
                                ProgressView()
                                    .tint(AppTheme.accent)
                                    .scaleEffect(0.85)
                                Text("本地识别中...")
                                    .font(.caption)
                                    .foregroundColor(AppTheme.accent)
                            }
                        }
                        
                        TextEditor(text: $extractedText)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.border, lineWidth: 1))
                            .foregroundColor(.white)
                    }
                    
                    if let err = errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(AppTheme.liveRed)
                    }
                    
                    // 底部确认导入按钮
                    Button(action: {
                        onTextExtracted(extractedText)
                        dismiss()
                    }) {
                        Text("导入到提词器")
                            .font(.headline.bold())
                            .foregroundColor(extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : .black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(
                                extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? AnyShapeStyle(AppTheme.elevatedBg)
                                    : AnyShapeStyle(AppTheme.heroGradient),
                                in: Capsule()
                            )
                    }
                    .disabled(extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(18)
            }
            .navigationTitle("拍照提取文字 (OCR)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(.white)
                }
            }
            .sheet(isPresented: $showPicker) {
                ImagePickerBridge(sourceType: pickerSource) { image in
                    selectedImage = image
                    runOCR(on: image)
                }
            }
        }
    }
    
    private func runOCR(on image: UIImage) {
        guard let cgImage = image.cgImage else {
            errorMessage = "无法读取图片像素"
            return
        }
        isProcessing = true
        errorMessage = nil
        
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest { req, err in
                DispatchQueue.main.async {
                    self.isProcessing = false
                    if let err = err {
                        self.errorMessage = "识别出错: \(err.localizedDescription)"
                        return
                    }
                    let observations = req.results as? [VNRecognizedTextObservation] ?? []
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    if lines.isEmpty {
                        self.errorMessage = "未识别到文字，请尝试拍清晰一点"
                    } else {
                        self.extractedText = lines.joined(separator: "\n")
                    }
                }
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true
            
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([request])
        }
    }
}

struct ImagePickerBridge: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onPicked: (UIImage) -> Void
    @Environment(\.dismiss) var dismiss
    
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = sourceType
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    
    class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: ImagePickerBridge
        init(_ parent: ImagePickerBridge) { self.parent = parent }
        
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            if let img = info[.originalImage] as? UIImage {
                parent.onPicked(img)
            }
            parent.dismiss()
        }
        
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
