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
    /// 队列归属标记：值为实例标识，避免多个监听器共用标记时
    /// 在别的监听器队列上误判“已在自身队列”而跳过同步。
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private var stream: FSEventStreamRef?
    private var contextInfo: UnsafeMutableRawPointer?
    private var pendingWorkItem: DispatchWorkItem?
    private var earliestPendingEventDate: Date?
    /// 合并事件的静默窗口。
    private let debounceInterval: TimeInterval = 0.55
    /// 事件持续不断时的最大延迟，保证界面不会被长任务饿死。
    private let maximumCoalescingLatency: TimeInterval = 2.5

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
        eventQueue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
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
            _, clientInfo, eventCount, eventPaths, eventFlags, _ in
            guard let clientInfo else {
                return
            }
            let context = Unmanaged<RepositoryWatcherContext>
                .fromOpaque(clientInfo)
                .takeUnretainedValue()
            guard let watcher = context.watcher else {
                return
            }
            // 未使用 UseCFTypes 创建流时，eventPaths 是 C 字符串数组。
            let rawPaths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            var shouldDeliver = false
            for index in 0..<eventCount {
                let flags = eventFlags[index]
                if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 {
                    // 仓库目录本身被移动或删除时必须刷新，让上层发现仓库失效。
                    shouldDeliver = true
                    break
                }
                guard let rawPath = rawPaths[index] else {
                    shouldDeliver = true
                    break
                }
                if watcher.isRelevantEventPath(String(cString: rawPath)) {
                    shouldDeliver = true
                    break
                }
            }
            if shouldDeliver {
                watcher.scheduleEventDelivery()
            }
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
    /// - Returns: 无返回值；已在事件队列上时直接清理，避免 sync 死锁。
    func stop() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            tearDownStream()
        } else {
            eventQueue.sync {
                tearDownStream()
            }
        }
    }

    /// 在事件队列上执行真正的流清理。
    private func tearDownStream() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        earliestPendingEventDate = nil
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

    /// 判断事件路径是否需要触发刷新。
    ///
    /// `.git` 内部的高频噪音（对象库、锁文件、reflog）会被忽略，
    /// 只保留 HEAD、引用和索引等真正影响界面状态的变化，
    /// 避免应用自身的 Git 命令与刷新互相触发形成循环。
    ///
    /// - Parameter path: FSEvents 报告的绝对路径。
    /// - Returns: 是否应当纳入刷新合并窗口。
    private func isRelevantEventPath(_ path: String) -> Bool {
        // 前缀必须带斜杠（或与 .git 本身完全相等），
        // 否则工作区顶层的 .gitmodules、.gitignore 会被误判为 .git 内部路径。
        let gitDirectory = repositoryPath + "/.git"
        if path == gitDirectory {
            return true
        }
        let gitDirectoryPrefix = gitDirectory + "/"
        guard path.hasPrefix(gitDirectoryPrefix) else {
            // 工作区文件的变化永远相关。
            return true
        }
        let internalPath = String(path.dropFirst(gitDirectoryPrefix.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if internalPath.isEmpty {
            return true
        }
        // 锁文件与临时文件是每条 Git 命令的伴生噪音。
        if internalPath.hasSuffix(".lock") || internalPath.hasSuffix(".tmp") {
            return false
        }
        let firstComponent = internalPath.split(separator: "/").first.map(String.init) ?? internalPath
        switch firstComponent {
        case "objects", "logs", "lfs", "modules", "worktrees", "gitlite-tmp":
            return false
        default:
            return true
        }
    }

    /// 把短时间内连续出现的文件事件合并为一个刷新回调。
    ///
    /// - Returns: 无返回值；回调在专用串行队列中执行。事件持续不断时
    ///   最迟 `maximumCoalescingLatency` 后仍会强制交付一次，避免长任务
    ///   期间界面完全不更新。
    private func scheduleEventDelivery() {
        let now = Date()
        let earliest = earliestPendingEventDate ?? now
        earliestPendingEventDate = earliest
        if now.timeIntervalSince(earliest) >= maximumCoalescingLatency {
            deliverPendingEvent()
            return
        }
        pendingWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.deliverPendingEvent()
        }
        pendingWorkItem = workItem
        eventQueue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }

    /// 交付合并后的事件并复位合并窗口。
    private func deliverPendingEvent() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        earliestPendingEventDate = nil
        eventHandler()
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
