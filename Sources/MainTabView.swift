import SwiftUI

enum MainTab: Int, CaseIterable {
    case scripts = 0
    case record = 1
    case hub = 2
    case timer = 3
    case settings = 4
    
    var title: String {
        switch self {
        case .scripts: return "脚本"
        case .record: return "开拍"
        case .hub: return "直播中心"
        case .timer: return "计时器"
        case .settings: return "设置"
        }
    }
    
    var icon: String {
        switch self {
        case .scripts: return "doc.text.fill"
        case .record: return "video.fill"
        case .hub: return "dot.radiowaves.left.and.right"
        case .timer: return "timer"
        case .settings: return "slider.horizontal.3"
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            floatingTabBar
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
        .fullScreenCover(item: $store.activeScriptForStudio) { script in
            TeleprompterView(script: script)
                .environmentObject(store)
        }
    }
    
    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases, id: \.rawValue) { tab in
                let isSelected = (selectedTab == tab)
                Button(action: {
                    if tab == .record {
                        if let first = store.scripts.first {
                            store.settings.studioMode = .video
                            store.activeScriptForStudio = first
                        } else {
                            selectedTab = .scripts
                        }
                    } else {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                            selectedTab = tab
                        }
                    }
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 18, weight: .bold))
                        Text(tab.title)
                            .font(.system(size: 10, weight: isSelected ? .heavy : .medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(isSelected ? .black : .white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        isSelected
                            ? Capsule().fill(AppTheme.accent).shadow(color: AppTheme.accent.opacity(0.45), radius: 8)
                            : nil
                    )
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.65), radius: 16, y: 8)
    }
}

struct QuickRecordRedirectView: View {
    @Binding var selectedTab: MainTab
    var body: some View { Color.clear.onAppear { selectedTab = .scripts } }
}
