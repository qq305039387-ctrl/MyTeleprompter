import SwiftUI

struct ScriptLibraryView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var searchText = ""
    @State private var selectedFolderId: UUID? = nil
    @State private var showingNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var showingNewScriptSheet = false
    @State private var isImportingFile = false
    @State private var showingOCRScanner = false
    @State private var importError: String? = nil
    
    private let gridColumns = [GridItem(.adaptive(minimum: 156, maximum: 210), spacing: 12)]
    
    var filteredScripts: [ScriptItem] {
        store.scripts.filter { item in
            let matchFolder = (selectedFolderId == nil) || (item.folderId == selectedFolderId)
            let matchSearch = searchText.isEmpty || item.title.localizedCaseInsensitiveContains(searchText) || item.content.localizedCaseInsensitiveContains(searchText)
            return matchFolder && matchSearch
        }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("脚本")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        HStack(spacing: 10) {
                            topCircleAction("camera.viewfinder") { showingOCRScanner = true }
                            topCircleAction("doc.badge.plus") { isImportingFile = true }
                            Button(action: { showingNewScriptSheet = true }) {
                                Image(systemName: "plus").font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.black).frame(width: 36, height: 36)
                                    .background(AppTheme.accent, in: Circle())
                            }
                        }
                    }
                    
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(AppTheme.textSecondary).font(.subheadline)
                        TextField("搜索脚本", text: $searchText).foregroundColor(.white).font(.subheadline)
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) { Image(systemName: "xmark.circle.fill").foregroundColor(.gray) }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border, lineWidth: 0.8))
                    
                    // 极简文件夹横向条
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            folderChip(title: "全部", count: store.scripts.count, isSelected: selectedFolderId == nil) { selectedFolderId = nil }
                            ForEach(store.folders) { folder in
                                let count = store.scripts.filter { $0.folderId == folder.id }.count
                                folderChip(title: folder.name, count: count, isSelected: selectedFolderId == folder.id) { selectedFolderId = folder.id }
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            if selectedFolderId == folder.id { selectedFolderId = nil }
                                            store.deleteFolder(folder)
                                        } label: { Label("删除文件夹", systemImage: "trash") }
                                    }
                            }
                            Button(action: { showingNewFolderAlert = true }) {
                                Image(systemName: "folder.badge.plus").font(.caption.bold())
                                    .foregroundColor(AppTheme.textSecondary)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(AppTheme.cardBg, in: Capsule())
                                    .overlay(Capsule().stroke(AppTheme.border, lineWidth: 0.8))
                            }
                        }
                    }
                    
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(filteredScripts) { script in
                            Button(action: { store.activeScriptForStudio = script }) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(script.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white).lineLimit(1)
                                    Text(script.content)
                                        .font(.caption)
                                        .foregroundColor(AppTheme.textSecondary)
                                        .multilineTextAlignment(.leading).lineLimit(4)
                                    Spacer(minLength: 0)
                                    HStack {
                                        Text("\(script.characterCount) 字")
                                        Spacer()
                                        Text(script.estimatedDurationText(wpm: store.settings.wordsPerMinute))
                                            .foregroundColor(AppTheme.accent)
                                    }
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.gray)
                                }
                                .padding(14).frame(height: 146, alignment: .topLeading)
                                .background(AppTheme.cardBg, in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.border, lineWidth: 0.8))
                            }
                            .contextMenu {
                                Button(role: .destructive) { store.deleteScript(script) } label: { Label("删除脚本", systemImage: "trash") }
                            }
                        }
                    }
                    Spacer(minLength: 90)
                }
                .padding(.horizontal, 18).padding(.top, 10)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .alert("新建文件夹", isPresented: $showingNewFolderAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("创建") { store.addFolder(name: newFolderName); newFolderName = "" }
            }
            .sheet(isPresented: $showingNewScriptSheet) {
                NewScriptSheet(folderId: selectedFolderId) { store.activeScriptForStudio = $0 }
            }
            .sheet(isPresented: $showingOCRScanner) {
                OCRScannerView { text in
                    let title = "拍照提字 " + Date().formatted(date: .omitted, time: .shortened)
                    store.activeScriptForStudio = store.addScript(title: title, content: text, folderId: selectedFolderId)
                }
            }
            .fileImporter(isPresented: $isImportingFile, allowedContentTypes: DocumentImporter.supportedTypes, allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let text = try DocumentImporter.extractText(from: url)
                        store.activeScriptForStudio = store.addScript(title: url.deletingPathExtension().lastPathComponent, content: text, folderId: selectedFolderId)
                    } catch { importError = error.localizedDescription }
                case .failure(let error): importError = error.localizedDescription
                }
            }
            .alert("导入失败", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: { Text(importError ?? "") }
        }
    }
    
    private func topCircleAction(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundColor(.white).frame(width: 36, height: 36)
                .background(AppTheme.cardBg, in: Circle())
                .overlay(Circle().stroke(AppTheme.border, lineWidth: 0.8))
        }
    }
    
    private func folderChip(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title) · \(count)")
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(isSelected ? Color.white : AppTheme.cardBg, in: Capsule())
                .foregroundColor(isSelected ? .black : .white.opacity(0.8))
                .overlay(Capsule().stroke(isSelected ? Color.clear : AppTheme.border, lineWidth: 0.8))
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
                Section("标题") { TextField("输入脚本标题", text: $title) }
                Section("正文") { TextEditor(text: $content).frame(minHeight: 220) }
                Section {
                    Button("从剪贴板粘贴") { if let str = UIPasteboard.general.string { content = str } }.foregroundColor(AppTheme.accent)
                }
            }
            .navigationTitle("新建脚本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开拍") {
                        let item = store.addScript(title: title, content: content, folderId: folderId)
                        dismiss(); onCreated(item)
                    }.disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).foregroundColor(AppTheme.accent)
                }
            }
        }
    }
}
