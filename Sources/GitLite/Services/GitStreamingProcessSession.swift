import Foundation
import Darwin

/// 管理一条可实时读取且可取消的 Git 子进程。
final class GitStreamingProcessSession: @unchecked Sendable {
    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let command: String
    private let outputHandler: @Sendable (String) -> Void
    private let stateLock = NSLock()
    private var continuation: CheckedContinuation<GitCommandResult, Error>?
    private var standardOutput = Data()
    private var standardError = Data()
    private var isFinished = false
    private var isCancellationRequested = false
    private var didTimeOut = false
    private var timeoutWorkItem: DispatchWorkItem?
    private let maximumCapturedBytes = 2_000_000
    private let maximumExecutionSeconds: TimeInterval = 120

    /// 创建一条只作用于指定仓库的 Git 进程会话。
    ///
    /// - Parameters:
    ///   - arguments: 不包含 Git 可执行文件本身的参数。
    ///   - repositoryURL: Git 仓库目录。
    ///   - command: 用于终端与错误提示的格式化命令。
    ///   - outputHandler: 收到标准输出或错误输出增量时执行的回调。
    /// - Returns: 已配置但尚未启动的进程会话。
    init(
        arguments: [String],
        repositoryURL: URL,
        command: String,
        outputHandler: @escaping @Sendable (String) -> Void
    ) {
        self.command = command
        self.outputHandler = outputHandler
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryURL.path] + arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.environment = ProcessInfo.processInfo.environment.merging(
            [
                "LC_ALL": "en_US.UTF-8",
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_EDITOR": "/usr/bin/false",
                "GIT_SEQUENCE_EDITOR": "/usr/bin/false",
                "GIT_MERGE_AUTOEDIT": "no"
            ]
        ) { _, newValue in newValue }
    }

    /// 启动 Git 进程并保存异步结果回调。
    ///
    /// - Parameter continuation: 进程结束后需要恢复的 Swift 并发 continuation。
    /// - Returns: 无返回值；结果通过 continuation 返回。
    func start(
        continuation: CheckedContinuation<GitCommandResult, Error>
    ) {
        stateLock.lock()
        if isCancellationRequested {
            stateLock.unlock()
            continuation.resume(
                throwing: GitLiteError.commandCancelled(command)
            )
            return
        }
        self.continuation = continuation
        stateLock.unlock()

        // 1. 在启动前安装双管道读取器，持续传递真实输出。
        outputPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            consume(handle.availableData, isStandardError: false)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            consume(handle.availableData, isStandardError: true)
        }

        // 2. 进程退出后统一排空管道并恢复异步调用。
        process.terminationHandler = { [self] process in
            finish(exitCode: process.terminationStatus)
        }

        do {
            // 3. 启动系统 Git；取消请求与启动并发发生时立即终止。
            try process.run()
            closeParentPipeWriters()
            stateLock.lock()
            let shouldCancel = isCancellationRequested
            stateLock.unlock()
            if shouldCancel, process.isRunning {
                process.terminate()
            } else {
                scheduleTimeout()
            }
        } catch {
            finish(error: error)
        }
    }

    /// 关闭父进程持有的标准输出和标准错误写端。
    ///
    /// - Returns: 无返回值；子进程持有独立描述符，不会中断其输出。
    private func closeParentPipeWriters() {
        outputPipe.fileHandleForWriting.closeFile()
        errorPipe.fileHandleForWriting.closeFile()
    }

    /// 请求终止当前 Git 进程。
    ///
    /// - Returns: 无返回值；尚未启动时会阻止启动，运行中会发送 terminate。
    func cancel() {
        terminateProcess(didTimeOut: false)
    }

    /// 安排命令超时，避免网络或远程服务异常时无限占用应用。
    ///
    /// - Returns: 无返回值；进程正常结束或主动取消时会撤销计时。
    private func scheduleTimeout() {
        let workItem = DispatchWorkItem { [weak self] in
            self?.terminateProcess(didTimeOut: true)
        }
        stateLock.lock()
        guard !isFinished, !isCancellationRequested else {
            stateLock.unlock()
            return
        }
        timeoutWorkItem?.cancel()
        timeoutWorkItem = workItem
        stateLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + maximumExecutionSeconds,
            execute: workItem
        )
    }

    /// 终止 Git 主进程及其后代进程。
    ///
    /// - Parameter didTimeOut: 是否由 120 秒超时触发。
    /// - Returns: 无返回值；未启动时会阻止后续启动。
    private func terminateProcess(didTimeOut: Bool) {
        stateLock.lock()
        guard !isFinished else {
            stateLock.unlock()
            return
        }
        isCancellationRequested = true
        self.didTimeOut = self.didTimeOut || didTimeOut
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let shouldTerminate = process.isRunning
        let processID = shouldTerminate ? process.processIdentifier : 0
        stateLock.unlock()
        if shouldTerminate {
            let descendantIDs = descendantProcessIDs(parentPID: processID)
            for descendantID in descendantIDs.reversed() {
                Darwin.kill(descendantID, SIGTERM)
            }
            process.terminate()
            forceTerminateIfNeeded(
                processIDs: descendantIDs + [processID]
            )
        }
    }

    /// 读取指定进程当前的全部后代进程标识。
    ///
    /// - Parameter parentPID: Git 主进程标识。
    /// - Returns: 从直接子进程向更深层后代排列的进程标识。
    private func descendantProcessIDs(parentPID: Int32) -> [Int32] {
        let psProcess = Process()
        let outputPipe = Pipe()
        psProcess.executableURL = URL(fileURLWithPath: "/bin/ps")
        psProcess.arguments = ["-axo", "pid=,ppid="]
        psProcess.standardOutput = outputPipe
        psProcess.standardError = FileHandle.nullDevice
        do {
            try psProcess.run()
            let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
            psProcess.waitUntilExit()
            guard psProcess.terminationStatus == 0 else {
                return []
            }
            var childrenByParent: [Int32: [Int32]] = [:]
            for line in String(decoding: output, as: UTF8.self)
                .split(whereSeparator: \.isNewline) {
                let values = line.split(whereSeparator: \.isWhitespace)
                guard values.count >= 2,
                      let processID = Int32(values[0]),
                      let parentID = Int32(values[1]) else {
                    continue
                }
                childrenByParent[parentID, default: []].append(processID)
            }
            var descendants: [Int32] = []
            var pending = childrenByParent[parentPID] ?? []
            while let processID = pending.first {
                pending.removeFirst()
                descendants.append(processID)
                pending.append(contentsOf: childrenByParent[processID] ?? [])
            }
            return descendants
        } catch {
            return []
        }
    }

    /// 在温和终止无效时强制清理本次 Git 命令的残留进程。
    ///
    /// - Parameter processIDs: Git 主进程及启动时解析到的全部后代标识。
    /// - Returns: 无返回值；仅处理半秒后仍存在的同一批进程。
    private func forceTerminateIfNeeded(processIDs: [Int32]) {
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + 0.5
        ) {
            for processID in processIDs where Darwin.kill(processID, 0) == 0 {
                Darwin.kill(processID, SIGKILL)
            }
        }
    }

    /// 接收单个管道的数据，并同时保存结果与发送界面增量。
    ///
    /// - Parameters:
    ///   - data: 当前读取到的字节。
    ///   - isStandardError: 是否来自标准错误管道。
    /// - Returns: 无返回值。
    private func consume(
        _ data: Data,
        isStandardError: Bool
    ) {
        guard !data.isEmpty else {
            return
        }
        stateLock.lock()
        if isStandardError {
            appendCapturedData(data, to: &standardError)
        } else {
            appendCapturedData(data, to: &standardOutput)
        }
        stateLock.unlock()
        outputHandler(String(decoding: data, as: UTF8.self))
    }

    /// 限制单条命令保存在内存中的输出大小。
    ///
    /// - Parameters:
    ///   - data: 新增输出数据。
    ///   - destination: 标准输出或标准错误缓冲区。
    /// - Returns: 无返回值；超过限制时仅保留最新内容。
    private func appendCapturedData(
        _ data: Data,
        to destination: inout Data
    ) {
        destination.append(data)
        guard destination.count > maximumCapturedBytes else {
            return
        }
        destination = destination.suffix(maximumCapturedBytes)
    }

    /// 正常结束进程并生成完整 Git 命令结果。
    ///
    /// - Parameter exitCode: Git 进程退出码。
    /// - Returns: 无返回值；只会完成一次 continuation。
    private func finish(exitCode: Int32) {
        // 1. 停止增量回调并排空退出瞬间尚未消费的数据。
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
        consume(
            outputPipe.fileHandleForReading.readDataToEndOfFile(),
            isStandardError: false
        )
        consume(
            errorPipe.fileHandleForReading.readDataToEndOfFile(),
            isStandardError: true
        )

        // 2. 原子读取最终状态，避免终止和启动异常重复恢复。
        stateLock.lock()
        guard !isFinished else {
            stateLock.unlock()
            return
        }
        isFinished = true
        let continuation = self.continuation
        self.continuation = nil
        let wasCancelled = isCancellationRequested
        let timedOut = didTimeOut
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let output = standardOutput
        let error = standardError
        stateLock.unlock()
        process.terminationHandler = nil

        // 3. 将主动终止与普通非零退出码明确区分。
        if timedOut {
            continuation?.resume(
                throwing: GitLiteError.commandTimedOut(command)
            )
        } else if wasCancelled {
            continuation?.resume(
                throwing: GitLiteError.commandCancelled(command)
            )
        } else {
            continuation?.resume(
                returning: GitCommandResult(
                    command: command,
                    standardOutput: String(decoding: output, as: UTF8.self),
                    standardError: String(decoding: error, as: UTF8.self),
                    exitCode: exitCode
                )
            )
        }
    }

    /// 处理进程无法启动等系统级异常。
    ///
    /// - Parameter error: Process 启动或调度异常。
    /// - Returns: 无返回值；只会完成一次 continuation。
    private func finish(error: Error) {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
        stateLock.lock()
        guard !isFinished else {
            stateLock.unlock()
            return
        }
        isFinished = true
        let continuation = self.continuation
        self.continuation = nil
        let wasCancelled = isCancellationRequested
        let timedOut = didTimeOut
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        stateLock.unlock()
        process.terminationHandler = nil
        continuation?.resume(
            throwing: timedOut
                ? GitLiteError.commandTimedOut(command)
                : wasCancelled
                    ? GitLiteError.commandCancelled(command)
                    : error
        )
    }
}
