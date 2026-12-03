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
    @State private var importError: String? = nil
    
    private let gridColumns = [
        GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 14)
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
                VStack(alignment: .leading, spacing: 22) {
                    // 顶部标题与导入按钮
                    HStack {
                        Text("脚本")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        HStack(spacing: 14) {
                            Button(action: { isImportingFile = true }) {
                                Image(systemName: "doc.badge.plus")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(AppTheme.accent)
                            }
                            Button(action: { showingNewScriptSheet = true }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.white)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(AppTheme.cardBg, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.border, lineWidth: 1))
                    }
                    
                    // 搜索栏
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.gray)
                        TextField("搜索", text: $searchText)
                            .foregroundColor(.white)
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(AppTheme.elevatedBg, in: Capsule())
                    
                    // 文件夹区块（可折叠）
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("文件夹")
                                .font(.title2.bold())
                                .foregroundColor(.white)
                            Button(action: { showingNewFolderAlert = true }) {
                                Image(systemName: "plus")
                                    .font(.title3.bold())
                                    .foregroundColor(AppTheme.accent)
                            }
                            Spacer()
                            Button(action: { withAnimation { isFoldersExpanded.toggle() } }) {
                                Image(systemName: isFoldersExpanded ? "chevron.up" : "chevron.down")
                                    .foregroundColor(AppTheme.accent)
                            }
                        }
                        
                        if isFoldersExpanded {
                            if store.folders.isEmpty {
                                Text("您还没有任何文件夹。点击 '+' 按钮添加新文件夹。")
                                    .font(.subheadline)
                                    .foregroundColor(.gray)
                                    .padding(.vertical, 4)
                            } else {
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
                                                } label: {
                                                    Label("删除文件夹", systemImage: "trash")
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    
                    // 脚本卡片网格区块（复刻截图卡片预览）
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("脚本")
                                .font(.title2.bold())
                                .foregroundColor(.white)
                            Button(action: { showingNewScriptSheet = true }) {
                                Image(systemName: "plus")
                                    .font(.title3.bold())
                                    .foregroundColor(AppTheme.accent)
                            }
                            Spacer()
                            Text("\(filteredScripts.count) 篇")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(filteredScripts) { script in
                                Button(action: {
                                    store.activeScriptForStudio = script
                                }) {
                                    VStack(spacing: 8) {
                                        ZStack(alignment: .topLeading) {
                                            RoundedRectangle(cornerRadius: 18)
                                                .fill(AppTheme.cardBg)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 18)
                                                        .stroke(AppTheme.border, lineWidth: 1)
                                                )
                                            Text(script.content)
                                                .font(.system(size: 12))
                                                .foregroundColor(.white.opacity(0.85))
                                                .multilineTextAlignment(.leading)
                                                .lineLimit(6)
                                                .padding(12)
                                        }
                                        .frame(height: 124)
                                        
                                        Text(script.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                    }
                                }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        store.deleteScript(script)
                                    } label: {
                                        Label("删除脚本", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    
                    Spacer(minLength: 90)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .alert("新建文件夹", isPresented: $showingNewFolderAlert) {
                TextField("输入文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("创建") {
                    store.addFolder(name: newFolderName)
                    newFolderName = ""
                }
            }
            .sheet(isPresented: $showingNewScriptSheet) {
                NewScriptSheet(folderId: selectedFolderId) { newItem in
                    store.activeScriptForStudio = newItem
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
                    } catch {
                        importError = error.localizedDescription
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .alert("导入失败", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }
    
    private func folderChip(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.caption)
                Text("\(title) (\(count))")
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isSelected ? AppTheme.accent : AppTheme.cardBg, in: Capsule())
            .foregroundColor(isSelected ? .black : .white)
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
                Section("标题") {
                    TextField("例如：抖音口播脚本", text: $title)
                }
                Section("脚本正文") {
                    TextEditor(text: $content)
                        .frame(minHeight: 220)
                }
                Section {
                    Button("从剪贴板粘贴") {
                        if let str = UIPasteboard.general.string {
                            content = str
                        }
                    }
                    .foregroundColor(AppTheme.accent)
                }
            }
            .navigationTitle("新建脚本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("打开提词器") {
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
