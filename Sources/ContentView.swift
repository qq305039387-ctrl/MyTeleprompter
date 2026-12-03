import SwiftUI

struct ContentView: View {
    @StateObject private var engine = TeleprompterEngine()
    @State private var isEditing: Bool = false
    @State private var isImportingFile: Bool = false
    @State private var fontSize: CGFloat = 24
    
    var body: some View {
        ZStack {
            // 1. 底层：实时相机画面
            CameraPreview(session: engine.captureSession)
                .ignoresSafeArea()
            
            VStack {
                // 2. 顶层：提词器 / 实时编辑区（紧贴前置镜头下方）
                VStack(spacing: 8) {
                    if isEditing {
                        // 实时编辑模式（不中断后台录像）
                        TextEditor(text: $engine.scriptText)
                            .font(.system(size: 18))
                            .scrollContentBackground(.hidden)
                            .background(Color.black.opacity(0.75))
                            .foregroundColor(.white)
                            .cornerRadius(12)
                            .frame(height: 220)
                    } else {
                        // 语音跟随滚动模式
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 14) {
                                    ForEach(Array(engine.scriptLines.enumerated()), id: \.offset) { index, line in
                                        Text(line)
                                            .font(.system(size: fontSize, weight: index == engine.currentLineIndex ? .bold : .regular))
                                            .foregroundColor(index == engine.currentLineIndex ? .yellow : .white.opacity(0.6))
                                            .id(index)
                                            .onTapGesture {
                                                // 支持手动点击某一行直接跳转进度
                                                engine.currentLineIndex = index
                                            }
                                    }
                                }
                                .padding()
                            }
                            .frame(height: 220)
                            .background(Color.black.opacity(0.5))
                            .cornerRadius(12)
                            .onChange(of: engine.currentLineIndex) { newIndex in
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    proxy.scrollTo(newIndex, anchor: .center)
                                }
                            }
                        }
                    }
                    
                    // 状态提示栏
                    HStack(spacing: 8) {
                        Text(engine.statusMessage)
                            .font(.caption)
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer()
                        
                        Button("导入文档") {
                            isImportingFile = true
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.8))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        
                        Button("粘贴台词") {
                            if let pasted = UIPasteboard.general.string {
                                engine.scriptText = pasted
                                engine.currentLineIndex = 0
                                engine.statusMessage = "已粘贴台词"
                            }
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.8))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 10)
                
                Spacer()
                
                // 3. 底部控制栏
                VStack(spacing: 16) {
                    // 字号调节滑块
                    HStack {
                        Text("字号").foregroundColor(.white).font(.caption)
                        Slider(value: $fontSize, in: 16...40, step: 1)
                            .accentColor(.yellow)
                    }
                    .padding(.horizontal, 30)
                    
                    HStack(spacing: 40) {
                        // 实时改稿开关
                        Button(action: { isEditing.toggle() }) {
                            VStack {
                                Image(systemName: isEditing ? "checkmark.circle.fill" : "pencil.circle.fill")
                                    .font(.system(size: 32))
                                Text(isEditing ? "完成" : "改稿").font(.caption)
                            }
                            .foregroundColor(.white)
                        }
                        
                        // 录制按钮
                        Button(action: { engine.toggleRecording() }) {
                            ZStack {
                                Circle()
                                    .stroke(Color.white, lineWidth: 4)
                                    .frame(width: 72, height: 72)
                                Circle()
                                    .fill(engine.isRecording ? Color.red : Color.white)
                                    .frame(width: engine.isRecording ? 32 : 58, height: engine.isRecording ? 32 : 58)
                                    .cornerRadius(engine.isRecording ? 8 : 29)
                            }
                        }
                        
                        // 重置进度按钮
                        Button(action: { engine.currentLineIndex = 0 }) {
                            VStack {
                                Image(systemName: "arrow.counterclockwise.circle.fill")
                                    .font(.system(size: 32))
                                Text("重头").font(.caption)
                            }
                            .foregroundColor(.white)
                        }
                    }
                }
                .padding(.bottom, 30)
            }
        }
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: DocumentImporter.supportedTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let selectedURL = urls.first else { return }
                do {
                    let extractedText = try DocumentImporter.extractText(from: selectedURL)
                    engine.scriptText = extractedText
                    engine.currentLineIndex = 0
                    engine.statusMessage = "已导入: \(selectedURL.lastPathComponent)"
                } catch {
                    engine.statusMessage = "导入失败: \(error.localizedDescription)"
                }
            case .failure(let error):
                engine.statusMessage = "选择取消: \(error.localizedDescription)"
            }
        }
    }
}
