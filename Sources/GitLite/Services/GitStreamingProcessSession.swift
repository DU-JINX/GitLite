import Foundation
import Darwin

/// 管理一条可实时读取且可取消的 Git 子进程。
final class GitStreamingProcessSession: @unchecked Sendable {
    /// 用 PID 与启动时间共同标识进程，避免 PID 被复用后误杀无关进程。
    private struct ProcessIdentity: Sendable {
        let processID: Int32
        let startSignature: String
    }

    /// 表示一次系统进程快照中的父子关系。
    private struct ProcessSnapshotEntry: Sendable {
        let identity: ProcessIdentity
        let parentProcessID: Int32
    }

    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let command: String
    private let outputHandler: @Sendable (String) -> Void
    private let stateLock = NSLock()
    private var continuation: CheckedContinuation<GitCommandResult, Error>?
    private var standardOutput = Data()
    private var standardError = Data()
    private var standardOutputDecodeRemainder = Data()
    private var standardErrorDecodeRemainder = Data()
    private var isOutputTruncated = false
    private var isFinished = false
    private var isCancellationRequested = false
    private var didTimeOut = false
    private var timeoutWorkItem: DispatchWorkItem?
    private let maximumCapturedBytes: Int
    private let keepsLatestCapturedOutput: Bool
    private let maximumExecutionSeconds: TimeInterval = 120
    private let terminationQueue = DispatchQueue(
        label: "cn.gitlite.streaming-termination",
        qos: .utility
    )

    /// 创建一条只作用于指定仓库的 Git 进程会话。
    ///
    /// - Parameters:
    ///   - arguments: 不包含 Git 可执行文件本身的参数。
    ///   - repositoryURL: Git 仓库目录。
    ///   - command: 用于终端与错误提示的格式化命令。
    ///   - outputHandler: 收到标准输出或错误输出增量时执行的回调。
    ///   - maximumCapturedBytes: 每个输出通道最多保留的字节数。
    ///   - keepsLatestCapturedOutput: 超限时是否保留最新内容；否则保留开头内容。
    /// - Returns: 已配置但尚未启动的进程会话。
    init(
        arguments: [String],
        repositoryURL: URL,
        command: String,
        outputHandler: @escaping @Sendable (String) -> Void,
        maximumCapturedBytes: Int = 2_000_000,
        keepsLatestCapturedOutput: Bool = true
    ) {
        self.command = command
        self.outputHandler = outputHandler
        self.maximumCapturedBytes = max(1, maximumCapturedBytes)
        self.keepsLatestCapturedOutput = keepsLatestCapturedOutput
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryURL.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.environment = GitService.gitProcessEnvironment()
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

        // 1. 在启动前安装双管道读取器，持续传递真实输出；读到 EOF 时
        //    立即卸载回调，避免系统在空数据上反复唤醒回调造成 CPU 空转。
        outputPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            consume(data, isStandardError: false)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            consume(data, isStandardError: true)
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
    ///   终止流程包含同步执行 `/bin/ps`，因此转移到后台队列，
    ///   避免阻塞触发取消的主线程或协作线程。
    func cancel() {
        stateLock.lock()
        isCancellationRequested = true
        stateLock.unlock()
        terminationQueue.async { [weak self] in
            self?.terminateProcess(didTimeOut: false)
        }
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
            let descendants = descendantProcessIdentities(parentPID: processID)
            for descendant in descendants.reversed() {
                Darwin.kill(descendant.processID, SIGTERM)
            }
            process.terminate()
            forceTerminateIfNeeded(
                descendants: descendants,
                mainProcessID: processID
            )
        }
    }

    /// 读取指定进程当前的全部后代进程身份。
    ///
    /// - Parameter parentPID: Git 主进程标识。
    /// - Returns: 从直接子进程向更深层后代排列的进程身份。
    private func descendantProcessIdentities(
        parentPID: Int32
    ) -> [ProcessIdentity] {
        let snapshot = readProcessSnapshot()
        var childrenByParent: [Int32: [ProcessIdentity]] = [:]
        for entry in snapshot {
            childrenByParent[entry.parentProcessID, default: []].append(
                entry.identity
            )
        }
        var descendants: [ProcessIdentity] = []
        var pending = childrenByParent[parentPID] ?? []
        var pendingIndex = 0
        while pendingIndex < pending.count {
            let identity = pending[pendingIndex]
            pendingIndex += 1
            descendants.append(identity)
            pending.append(
                contentsOf: childrenByParent[identity.processID] ?? []
            )
        }
        return descendants
    }

    /// 读取系统当前进程的 PID、父 PID 与启动时间快照。
    ///
    /// - Returns: 可用于追踪进程重挂载并识别 PID 复用的快照；读取失败返回空。
    private func readProcessSnapshot() -> [ProcessSnapshotEntry] {
        let psProcess = Process()
        let outputPipe = Pipe()
        psProcess.executableURL = URL(fileURLWithPath: "/bin/ps")
        psProcess.arguments = ["-axo", "pid=,ppid=,lstart="]
        psProcess.standardOutput = outputPipe
        psProcess.standardError = FileHandle.nullDevice
        do {
            try psProcess.run()
            let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
            psProcess.waitUntilExit()
            guard psProcess.terminationStatus == 0 else {
                return []
            }
            return String(decoding: output, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .compactMap { line -> ProcessSnapshotEntry? in
                    let values = line.split(whereSeparator: \.isWhitespace)
                    guard values.count >= 7,
                          let processID = Int32(values[0]),
                          let parentID = Int32(values[1]) else {
                        return nil
                    }
                    let startSignature = values
                        .dropFirst(2)
                        .map(String.init)
                        .joined(separator: " ")
                    return ProcessSnapshotEntry(
                        identity: ProcessIdentity(
                            processID: processID,
                            startSignature: startSignature
                        ),
                        parentProcessID: parentID
                    )
                }
        } catch {
            return []
        }
    }

    /// 在温和终止无效时强制清理本次 Git 命令的残留进程。
    ///
    /// - Parameters:
    ///   - descendants: 发送 SIGTERM 前捕获的全部后代进程身份。
    ///   - mainProcessID: Git 主进程标识。
    /// - Returns: 无返回值；仅处理半秒后仍为同一启动实例的进程。
    private func forceTerminateIfNeeded(
        descendants: [ProcessIdentity],
        mainProcessID: Int32
    ) {
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + 0.5
        ) { [self] in
            // 后代可能已因主进程退出而被重新挂载，不能再依赖原父 PID。
            // 用启动前捕获的 PID + 启动时间核对当前全量快照，既能找到孤儿
            // 进程，也能避免 PID 已被复用时误杀无关进程。
            let currentIdentities = Dictionary(
                uniqueKeysWithValues: self.readProcessSnapshot().map {
                    ($0.identity.processID, $0.identity.startSignature)
                }
            )
            for descendant in descendants {
                if currentIdentities[descendant.processID]
                    == descendant.startSignature {
                    Darwin.kill(descendant.processID, SIGKILL)
                }
            }
            // Foundation 可能已回收主进程并复用其 PID，主进程必须以
            // Process 自身状态为准，不能仅依赖系统快照。
            if self.process.isRunning {
                Darwin.kill(mainProcessID, SIGKILL)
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
        let text: String
        if isStandardError {
            appendCapturedData(data, to: &standardError)
            text = Self.decodeUTF8Chunk(data, remainder: &standardErrorDecodeRemainder)
        } else {
            appendCapturedData(data, to: &standardOutput)
            text = Self.decodeUTF8Chunk(data, remainder: &standardOutputDecodeRemainder)
        }
        stateLock.unlock()
        if !text.isEmpty {
            outputHandler(text)
        }
    }

    /// 解码单个输出块，保留跨块的不完整 UTF-8 序列到下一次解码。
    ///
    /// - Parameters:
    ///   - data: 当前读取到的字节。
    ///   - remainder: 上一块遗留的不完整多字节序列；本次会更新。
    /// - Returns: 已完整解码的文本；中文等多字节字符不会再被块边界截断成乱码。
    private static func decodeUTF8Chunk(
        _ data: Data,
        remainder: inout Data
    ) -> String {
        var bytes = remainder
        bytes.append(data)
        remainder = Data()
        guard !bytes.isEmpty else {
            return ""
        }

        // 1. 只检查末尾至多 4 字节即可判断收尾序列是否完整，
        //    避免为高吞吐输出整块复制字节数组。
        let buffer = [UInt8](bytes.suffix(4))
        var incompleteTailCount = 0
        var scanIndex = buffer.count - 1
        var scannedContinuations = 0
        while scanIndex >= 0, scannedContinuations < 3 {
            let byte = buffer[scanIndex]
            if byte & 0b1100_0000 == 0b1000_0000 {
                // 延续字节，继续向前找首字节。
                scannedContinuations += 1
                scanIndex -= 1
                continue
            }
            let expectedLength: Int
            if byte & 0b1000_0000 == 0 {
                expectedLength = 1
            } else if byte & 0b1110_0000 == 0b1100_0000 {
                expectedLength = 2
            } else if byte & 0b1111_0000 == 0b1110_0000 {
                expectedLength = 3
            } else if byte & 0b1111_1000 == 0b1111_0000 {
                expectedLength = 4
            } else {
                expectedLength = 1
            }
            let availableLength = buffer.count - scanIndex
            if expectedLength > availableLength {
                incompleteTailCount = availableLength
            }
            break
        }

        // 2. 完整部分立即解码，不完整的尾部字节留给下一块。
        if incompleteTailCount > 0 {
            remainder = bytes.suffix(incompleteTailCount)
            bytes = bytes.prefix(bytes.count - incompleteTailCount)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 限制单条命令保存在内存中的输出大小。
    ///
    /// - Parameters:
    ///   - data: 新增输出数据。
    ///   - destination: 标准输出或标准错误缓冲区。
    /// - Returns: 无返回值；超过限制时仅保留最新内容并记录截断。
    private func appendCapturedData(
        _ data: Data,
        to destination: inout Data
    ) {
        if !keepsLatestCapturedOutput {
            let remainingBytes = maximumCapturedBytes - destination.count
            guard remainingBytes > 0 else {
                isOutputTruncated = true
                return
            }
            if data.count > remainingBytes {
                destination.append(contentsOf: data.prefix(remainingBytes))
                isOutputTruncated = true
            } else {
                destination.append(data)
            }
            return
        }
        destination.append(data)
        // 留出裁剪余量：超限后不必每个数据块都整体搬移 2 MB 缓冲，
        // 只在累积超出余量时一次性裁回上限。
        guard destination.count > maximumCapturedBytes + 512_000 else {
            return
        }
        destination = destination.suffix(maximumCapturedBytes)
        isOutputTruncated = true
    }

    /// 正常结束进程并生成完整 Git 命令结果。
    ///
    /// - Parameter exitCode: Git 进程退出码。
    /// - Returns: 无返回值；只会完成一次 continuation。
    private func finish(exitCode: Int32) {
        // 1. 停止增量回调，并用非阻塞方式排空退出瞬间尚未消费的数据。
        //    不能用 readDataToEndOfFile：若 Git 的某个后代进程（如后台钩子）
        //    继承了管道写端并继续存活，EOF 永远不会到来，会话就会永久挂起。
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
        drainRemainingData(
            from: outputPipe.fileHandleForReading,
            isStandardError: false
        )
        drainRemainingData(
            from: errorPipe.fileHandleForReading,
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
        let truncated = isOutputTruncated
        stateLock.unlock()
        process.terminationHandler = nil
        outputPipe.fileHandleForReading.closeFile()
        errorPipe.fileHandleForReading.closeFile()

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
            let retainedOutputDescription = keepsLatestCapturedOutput ? "最后" : "前"
            let capturedLimitDescription: String
            if maximumCapturedBytes >= 1_000_000 {
                capturedLimitDescription = "\(maximumCapturedBytes / 1_000_000) MB"
            } else if maximumCapturedBytes >= 1_000 {
                capturedLimitDescription = "\(maximumCapturedBytes / 1_000) KB"
            } else {
                capturedLimitDescription = "\(maximumCapturedBytes) B"
            }
            let truncationNotice = truncated
                ? "[输出过长，仅保留\(retainedOutputDescription) \(capturedLimitDescription)]\n"
                : ""
            continuation?.resume(
                returning: GitCommandResult(
                    command: command,
                    standardOutput: truncationNotice + String(decoding: output, as: UTF8.self),
                    standardError: String(decoding: error, as: UTF8.self),
                    exitCode: exitCode
                )
            )
        }
    }

    /// 以非阻塞方式读尽管道中已有的数据。
    ///
    /// - Parameters:
    ///   - handle: 管道读端。
    ///   - isStandardError: 是否来自标准错误管道。
    /// - Returns: 无返回值；即使写端被孤儿进程占用也不会阻塞。
    private func drainRemainingData(
        from handle: FileHandle,
        isStandardError: Bool
    ) {
        let descriptor = handle.fileDescriptor
        guard descriptor >= 0 else {
            return
        }
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0 else {
            return
        }
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                consume(Data(bytes: buffer, count: count), isStandardError: isStandardError)
                continue
            }
            // 被信号打断时重试，避免把 EINTR 当作管道读尽而丢数据。
            if count == -1 && errno == EINTR {
                continue
            }
            break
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
