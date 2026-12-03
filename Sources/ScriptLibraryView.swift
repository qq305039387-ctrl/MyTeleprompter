import SwiftUI

struct ScriptLibraryView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var searchText = ""
    @State private var selectedFolderId: UUID? = nil
    @State private var isFoldersExpanded = true
    @State private var showingNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var showingNewScriptSheet = false
    @State private var isImportingFile = false
    @State private var showingOCRScanner = false
    @State private var importError: String? = nil
    
    private let gridColumns = [
        GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 14)
    ]
    
    var filteredScripts: [ScriptItem] {
        store.scripts.filter { item in
            let matchFolder = (selectedFolderId == nil) || (item.folderId == selectedFolderId)
            let matchSearch = searchText.isEmpty
                || item.title.localizedCaseInsensitiveContains(searchText)
                || item.content.localizedCaseInsensitiveContains(searchText)
            return matchFolder && matchSearch
        }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 前卫大标题 + 拍照提字 / 导入 / 新建三联霓虹胶囊
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("STUDIO")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundColor(AppTheme.accent)
                                .tracking(3)
                            Text("我的脚本")
                                .font(.system(size: 32, weight: .black))
                                .foregroundColor(.white)
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            // 新增：拍照提字 (OCR)
                            Button(action: { showingOCRScanner = true }) {
                                Image(systemName: "camera.viewfinder")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(.black)
                                    .frame(width: 38, height: 38)
                                    .background(AppTheme.cyberCyan, in: Circle())
                                    .shadow(color: AppTheme.cyberCyan.opacity(0.4), radius: 6)
                            }
                            Button(action: { isImportingFile = true }) {
                                Image(systemName: "doc.badge.plus")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 38, height: 38)
                                    .background(AppTheme.elevatedBg, in: Circle())
                                    .overlay(Circle().stroke(AppTheme.border, lineWidth: 1))
                            }
                            Button(action: { showingNewScriptSheet = true }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .black))
                                    .foregroundColor(.black)
                                    .frame(width: 38, height: 38)
                                    .background(AppTheme.accent, in: Circle())
                                    .shadow(color: AppTheme.accent.opacity(0.4), radius: 6)
                            }
                        }
                    }
                    
                    // 搜索栏
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundColor(AppTheme.accent)
                        TextField("搜索脚本或关键词...", text: $searchText).foregroundColor(.white)
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.border, lineWidth: 1))
                    
                    // 文件夹区
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("文件夹")
                                .font(.headline.bold())
                                .foregroundColor(.white)
                            Button(action: { showingNewFolderAlert = true }) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundColor(AppTheme.accent)
                            }
                            Spacer()
                            Button(action: { withAnimation { isFoldersExpanded.toggle() } }) {
                                Image(systemName: isFoldersExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption.bold())
                                    .foregroundColor(.gray)
                            }
                        }
                        
                        if isFoldersExpanded {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    folderChip(title: "全部", count: store.scripts.count, isSelected: selectedFolderId == nil) {
                                        selectedFolderId = nil
                                    }
                                    ForEach(store.folders) { folder in
                                        let count = store.scripts.filter { $0.folderId == folder.id }.count
                                        folderChip(title: folder.name, count: count, isSelected: selectedFolderId == folder.id) {
                                            selectedFolderId = folder.id
                                        }
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                if selectedFolderId == folder.id { selectedFolderId = nil }
                                                store.deleteFolder(folder)
                                            } label: { Label("删除文件夹", systemImage: "trash") }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    
                    // 脚本卡片网格（带字数与预计口播时长徽章）
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(filteredScripts) { script in
                            Button(action: { store.activeScriptForStudio = script }) {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("\(script.characterCount)字")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(AppTheme.accentSoft, in: Capsule())
                                            .foregroundColor(AppTheme.accent)
                                        Spacer()
                                        Text(script.estimatedDurationText(wpm: store.settings.wordsPerMinute))
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .foregroundColor(AppTheme.cyberCyan)
                                    }
                                    
                                    Text(script.title)
                                        .font(.headline.bold())
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    
                                    Text(script.content)
                                        .font(.caption)
                                        .foregroundColor(.white.opacity(0.65))
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(4)
                                    
                                    Spacer(minLength: 0)
                                }
                                .padding(14)
                                .frame(height: 156, alignment: .topLeading)
                                .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 20))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 20)
                                        .stroke(AppTheme.border, lineWidth: 1)
                                )
                            }
                            .contextMenu {
                                Button(role: .destructive) { store.deleteScript(script) } label: {
                                    Label("删除脚本", systemImage: "trash")
                                }
                            }
                        }
                    }
                    
                    Spacer(minLength: 96)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .alert("新建文件夹", isPresented: $showingNewFolderAlert) {
                TextField("输入文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("创建") { store.addFolder(name: newFolderName); newFolderName = "" }
            }
            .sheet(isPresented: $showingNewScriptSheet) {
                NewScriptSheet(folderId: selectedFolderId) { newItem in
                    store.activeScriptForStudio = newItem
                }
            }
            .sheet(isPresented: $showingOCRScanner) {
                OCRScannerView { text in
                    let title = "拍照提字 " + Date().formatted(date: .omitted, time: .shortened)
                    let item = store.addScript(title: title, content: text, folderId: selectedFolderId)
                    store.activeScriptForStudio = item
                }
            }
            .fileImporter(
                isPresented: $isImportingFile,
                allowedContentTypes: DocumentImporter.supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let text = try DocumentImporter.extractText(from: url)
                        let title = url.deletingPathExtension().lastPathComponent
                        let item = store.addScript(title: title, content: text, folderId: selectedFolderId)
                        store.activeScriptForStudio = item
                    } catch { importError = error.localizedDescription }
                case .failure(let error): importError = error.localizedDescription
                }
            }
            .alert("导入失败", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: { Text(importError ?? "") }
        }
    }
    
    private func folderChip(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.caption2)
                Text("\(title) (\(count))").font(.caption.bold())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isSelected ? AppTheme.accent : AppTheme.cardBg, in: Capsule())
            .foregroundColor(isSelected ? .black : .white)
            .overlay(Capsule().stroke(isSelected ? Color.clear : AppTheme.border, lineWidth: 1))
        }
    }
}

struct NewScriptSheet: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) var dismiss
    let folderId: UUID?
    let onCreated: (ScriptItem) -> Void
    
    @State private var title = ""
    @State private var content = ""
    
    var body: some View {
        NavigationStack {
            Form {
                Section("标题") { TextField("例如：口播脚本 01", text: $title) }
                Section("脚本正文") { TextEditor(text: $content).frame(minHeight: 220) }
                Section {
                    Button("从剪贴板粘贴") {
                        if let str = UIPasteboard.general.string { content = str }
                    }
                    .foregroundColor(AppTheme.accent)
                }
            }
            .navigationTitle("新建脚本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("进入拍摄台") {
                        let item = store.addScript(title: title, content: content, folderId: folderId)
                        dismiss()
                        onCreated(item)
                    }
                    .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .foregroundColor(AppTheme.accent)
                }
            }
        }
    }
}
