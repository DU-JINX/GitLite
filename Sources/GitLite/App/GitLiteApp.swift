import AppKit
import SwiftUI

/// 应用委托：保证 Dock 退出、注销和 ⌘Q 等所有真正退出路径都会清理后台任务。
@MainActor
final class GitLiteAppDelegate: NSObject, NSApplicationDelegate {
    /// 由应用入口注入的共享视图模型；弱引用避免形成循环。
    weak var model: AppViewModel?

    /// 在应用即将退出时停止文件监听与后台任务。
    ///
    /// - Parameter notification: 系统退出通知。
    /// - Returns: 无返回值；关闭窗口不会触发此清理。
    func applicationWillTerminate(_ notification: Notification) {
        model?.prepareForTermination()
    }
}

/// GitLite macOS 应用入口。
@main
struct GitLiteApp: App {
    @NSApplicationDelegateAdaptor(GitLiteAppDelegate.self) private var appDelegate
    @StateObject private var model = AppViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(model.themeMode.colorScheme)
                .frame(minWidth: 1180, minHeight: 720)
                .onAppear {
                    // 让应用委托持有视图模型；清理只在真正退出时执行，
                    // 关闭窗口不再误停 FSEvents 监听。
                    appDelegate.model = model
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
                    // 统一走系统退出流程，由应用委托负责清理。
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command])
            }
        }
    }
}
