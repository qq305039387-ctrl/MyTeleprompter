import SwiftUI

struct ScriptLibraryView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var selectedFolderId: UUID? = nil // nil 表示“全部脚本”
    @State private var showingNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var showingNewScriptSheet = false
    @State private var isImportingFile = false
    @State private var importError: String? = nil
    @State private var activeScript: ScriptItem? = nil
    
    var filteredScripts: [ScriptItem] {
        if let folderId = selectedFolderId {
            return store.scripts.filter { $0.folderId == folderId }
        }
        return store.scripts
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 顶部文件夹横向筛选栏
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        FolderChip(title: "全部 (\(store.scripts.count))", isSelected: selectedFolderId == nil) {
                            selectedFolderId = nil
                        }
                        
                        ForEach(store.folders) { folder in
                            let count = store.scripts.filter { $0.folderId == folder.id }.count
                            FolderChip(title: "\(folder.name) (\(count))", isSelected: selectedFolderId == folder.id) {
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
                        
                        Button(action: { showingNewFolderAlert = true }) {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.blue.opacity(0.15))
                                .foregroundColor(.blue)
                                .cornerRadius(16)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }
                .background(Color(.systemGroupedBackground))
                
                // 脚本列表
                List {
                    ForEach(filteredScripts) { script in
                        Button(action: { activeScript = script }) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(script.title)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Text("\(script.characterCount) 字")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(script.content)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                Text(script.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            store.deleteScript(filteredScripts[index])
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("我的脚本")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button(action: { isImportingFile = true }) {
                        Image(systemName: "doc.badge.plus")
                    }
                    Button(action: { showingNewScriptSheet = true }) {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .alert("新建文件夹", isPresented: $showingNewFolderAlert) {
                TextField("输入文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("创建") {
                    store.addFolder(name: newFolderName)
                    newFolderName = ""
                }
            }
            .sheet(isPresented: $showingNewScriptSheet) {
                NewScriptSheet(folderId: selectedFolderId ?? store.folders.first?.id) { newItem in
                    activeScript = newItem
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
                        let item = store.addScript(title: title, content: text, folderId: selectedFolderId ?? store.folders.first?.id)
                        activeScript = item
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
            .fullScreenCover(item: $activeScript) { script in
                TeleprompterView(script: script)
            }
        }
    }
}

struct FolderChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .fontWeight(isSelected ? .bold : .regular)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(isSelected ? Color.blue : Color(.secondarySystemGroupedBackground))
                .foregroundColor(isSelected ? .white : .primary)
                .cornerRadius(16)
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
                    TextField("例如：口播脚本 01", text: $title)
                }
                Section("正文内容") {
                    TextEditor(text: $content)
                        .frame(minHeight: 220)
                }
                Section {
                    Button("从剪贴板粘贴正文") {
                        if let str = UIPasteboard.general.string {
                            content = str
                        }
                    }
                }
            }
            .navigationTitle("新建脚本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始提词") {
                        let item = store.addScript(title: title, content: content, folderId: folderId)
                        dismiss()
                        onCreated(item)
                    }
                    .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
