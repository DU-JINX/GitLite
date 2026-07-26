import CoreServices
import Foundation

/// 递归监听所选仓库文件变化，并把密集事件合并为一次刷新请求。
final class RepositoryFileWatcher: @unchecked Sendable {
    private let repositoryPath: String
    private let eventHandler: @Sendable () -> Void
    private let eventQueue = DispatchQueue(
        label: "cn.gitlite.repository-watcher",
        qos: .utility
    )
    private var stream: FSEventStreamRef?
    private var contextInfo: UnsafeMutableRawPointer?
    private var pendingWorkItem: DispatchWorkItem?

    /// 创建指定仓库的递归文件监听器。
    ///
    /// - Parameters:
    ///   - repositoryPath: 仓库根目录绝对路径。
    ///   - eventHandler: 合并文件事件后执行的刷新回调。
    /// - Returns: 尚未启动的监听器。
    init(
        repositoryPath: String,
        eventHandler: @escaping @Sendable () -> Void
    ) {
        self.repositoryPath = repositoryPath
        self.eventHandler = eventHandler
    }

    /// 释放监听器时同步停止底层 FSEvents 流。
    deinit {
        stop()
    }

    /// 启动递归 FSEvents 监听。
    ///
    /// - Returns: 无返回值；创建失败时保持停止状态。
    func start() {
        guard stream == nil else {
            return
        }
        let contextBox = RepositoryWatcherContext(watcher: self)
        let contextInfo = Unmanaged.passRetained(contextBox).toOpaque()
        var context = FSEventStreamContext(
            version: 0,
            info: contextInfo,
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = {
            _, clientInfo, _, _, _, _ in
            guard let clientInfo else {
                return
            }
            let context = Unmanaged<RepositoryWatcherContext>
                .fromOpaque(clientInfo)
                .takeUnretainedValue()
            context.watcher?.scheduleEventDelivery()
        }
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [repositoryPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.45,
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagWatchRoot
            )
        ) else {
            Unmanaged<RepositoryWatcherContext>
                .fromOpaque(contextInfo)
                .release()
            return
        }
        self.contextInfo = contextInfo
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, eventQueue)
        FSEventStreamStart(stream)
    }

    /// 停止监听并释放 FSEvents 资源。
    ///
    /// - Returns: 无返回值。
    func stop() {
        eventQueue.sync {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            guard let stream else {
                return
            }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            if let contextInfo {
                Unmanaged<RepositoryWatcherContext>
                    .fromOpaque(contextInfo)
                    .release()
                self.contextInfo = nil
            }
        }
    }

    /// 把短时间内连续出现的文件事件合并为一个刷新回调。
    ///
    /// - Returns: 无返回值；回调在专用串行队列中执行。
    private func scheduleEventDelivery() {
        pendingWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.eventHandler()
        }
        pendingWorkItem = workItem
        eventQueue.asyncAfter(deadline: .now() + 0.55, execute: workItem)
    }
}

/// 为 FSEvents C 回调安全保存监听器的弱引用。
private final class RepositoryWatcherContext: @unchecked Sendable {
    weak var watcher: RepositoryFileWatcher?

    /// 创建不延长监听器生命周期的回调上下文。
    ///
    /// - Parameter watcher: 接收文件事件的仓库监听器。
    /// - Returns: 可交给 FSEvents 持有的上下文对象。
    init(watcher: RepositoryFileWatcher) {
        self.watcher = watcher
    }
}
