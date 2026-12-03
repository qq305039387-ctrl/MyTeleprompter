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
        case .record: return "录制"
        case .hub: return "中心"
        case .timer: return "可视计时器"
        case .settings: return "设置"
        }
    }
    
    var icon: String {
        switch self {
        case .scripts: return "doc.text.fill"
        case .record: return "video"
        case .hub: return "square.grid.2x2"
        case .timer: return "timer"
        case .settings: return "gearshape.fill"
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
                case .scripts:
                    ScriptLibraryView()
                case .record:
                    QuickRecordRedirectView(selectedTab: $selectedTab)
                case .hub:
                    HubCenterView()
                case .timer:
                    VisualTimerView()
                case .settings:
                    AppSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            // 底部悬浮毛玻璃胶囊导航栏（复刻截图设计）
            floatingTabBar
                .padding(.horizontal, 16)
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
                        // 点击“录制”直接打开当前第一个脚本进入录制台
                        if let first = store.scripts.first {
                            store.settings.studioMode = .video
                            store.activeScriptForStudio = first
                        } else {
                            selectedTab = .scripts
                        }
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            selectedTab = tab
                        }
                    }
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 19, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundColor(isSelected ? AppTheme.accent : .white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        isSelected ? Capsule().fill(Color.white.opacity(0.12)) : nil
                    )
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
    }
}

struct QuickRecordRedirectView: View {
    @Binding var selectedTab: MainTab
    var body: some View {
        Color.clear.onAppear { selectedTab = .scripts }
    }
}
