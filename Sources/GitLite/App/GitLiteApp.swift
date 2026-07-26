import AppKit
import SwiftUI

/// GitLite macOS 应用入口。
@main
struct GitLiteApp: App {
    @StateObject private var model = AppViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(model.themeMode.colorScheme)
                .frame(minWidth: 1180, minHeight: 720)
                .onDisappear {
                    model.prepareForTermination()
                }
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("选择工作区…") {
                    model.chooseWorkspace()
                }
                .keyboardShortcut("o", modifiers: [.command])
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出 GitLite") {
                    model.prepareForTermination()
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command])
            }
        }
    }
}
