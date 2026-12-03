import SwiftUI

enum MainTab: Int, CaseIterable {
    case scripts = 0, record = 1, hub = 2, timer = 3, settings = 4
    var title: String {
        switch self {
        case .scripts: return "脚本"; case .record: return "开拍"
        case .hub: return "直播"; case .timer: return "计时"; case .settings: return "设置"
        }
    }
    var icon: String {
        switch self {
        case .scripts: return "doc.text"; case .record: return "video.fill"
        case .hub: return "dot.radiowaves.left.and.right"; case .timer: return "timer"; case .settings: return "gearshape"
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var selectedTab: MainTab = .scripts
    
    var body: some View {
        ZStack(alignment: .bottom) {
            AppTheme.bg.ignoresSafeArea()
            Group {
                switch selectedTab {
                case .scripts: ScriptLibraryView()
                case .record: QuickRecordRedirectView(selectedTab: $selectedTab)
                case .hub: HubCenterView()
                case .timer: VisualTimerView()
                case .settings: AppSettingsView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack(spacing: 4) {
                ForEach(MainTab.allCases, id: \.rawValue) { tab in
                    let isSelected = (selectedTab == tab)
                    Button(action: {
                        if tab == .record {
                            if let first = store.scripts.first { store.settings.studioMode = .video; store.activeScriptForStudio = first }
                            else { selectedTab = .scripts }
                        } else {
                            withAnimation(.easeInOut(duration: 0.2)) { selectedTab = tab }
                        }
                    }) {
                        VStack(spacing: 4) {
                            Image(systemName: tab.icon).font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                            Text(tab.title).font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                        }
                        .foregroundColor(isSelected ? AppTheme.accent : .white.opacity(0.65))
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(isSelected ? Capsule().fill(Color.white.opacity(0.09)) : nil)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(AppTheme.border, lineWidth: 0.8))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            .padding(.horizontal, 18).padding(.bottom, 8)
        }
        .fullScreenCover(item: $store.activeScriptForStudio) { script in
            TeleprompterView(script: script).environmentObject(store)
        }
    }
}

struct QuickRecordRedirectView: View {
    @Binding var selectedTab: MainTab
    var body: some View { Color.clear.onAppear { selectedTab = .scripts } }
}
