import SwiftUI
import Vision
import UIKit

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
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Button(action: {
                            pickerSource = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
                            showPicker = true
                        }) {
                            Label("拍照提字", systemImage: "camera.viewfinder")
                                .font(.subheadline.bold()).foregroundColor(.black)
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                                .background(AppTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                        }
                        Button(action: { pickerSource = .photoLibrary; showPicker = true }) {
                            Label("相册选图", systemImage: "photo")
                                .font(.subheadline.bold()).foregroundColor(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                                .background(AppTheme.elevatedBg, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    if let img = selectedImage {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 140).cornerRadius(12)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("识别结果").font(.caption).foregroundColor(AppTheme.textSecondary)
                            Spacer()
                            if isProcessing { ProgressView().tint(AppTheme.accent).scaleEffect(0.8) }
                        }
                        TextEditor(text: $extractedText)
                            .font(.body).scrollContentBackground(.hidden).padding(10)
                            .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.border, lineWidth: 1))
                            .foregroundColor(.white)
                    }
                    if let err = errorMessage { Text(err).font(.caption).foregroundColor(AppTheme.liveRed) }
                    Button(action: { onTextExtracted(extractedText); dismiss() }) {
                        Text("导入到提词器").font(.headline).foregroundColor(extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : .black)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .background(extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppTheme.elevatedBg : AppTheme.accent, in: Capsule())
                    }.disabled(extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(18)
            }
            .navigationTitle("拍照提取文字").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(isPresented: $showPicker) {
                ImagePickerBridge(sourceType: pickerSource) { img in selectedImage = img; runOCR(on: img) }
            }
        }
    }
    
    private func runOCR(on image: UIImage) {
        guard let cg = image.cgImage else { errorMessage = "无法读取图片"; return }
        isProcessing = true; errorMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let req = VNRecognizeTextRequest { r, err in
                DispatchQueue.main.async {
                    self.isProcessing = false
                    if let err = err { self.errorMessage = err.localizedDescription; return }
                    let lines = (r.results as? [VNRecognizedTextObservation] ?? []).compactMap { $0.topCandidates(1).first?.string }
                    if lines.isEmpty { self.errorMessage = "未识别到文字" } else { self.extractedText = lines.joined(separator: "\n") }
                }
            }
            req.recognitionLevel = .accurate; req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]; req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        }
    }
}

struct ImagePickerBridge: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onPicked: (UIImage) -> Void
    @Environment(\.dismiss) var dismiss
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController(); p.sourceType = sourceType; p.delegate = context.coordinator; return p
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: ImagePickerBridge
        init(_ p: ImagePickerBridge) { self.parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onPicked(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
