import AppKit
import Foundation

@MainActor
final class USBCreatorEngine: ObservableObject {
    @Published var selectedISO: ISOInfo?
    @Published var availableDrives: [USBDrive] = []
    @Published var selectedDriveID: String?
    @Published var ejectWhenDone: Bool = true

    @Published var dependencies: DependencyStatus = DependencyStatus(wimlibPath: nil, brewPath: nil)
    @Published var isInstallingWimlib: Bool = false

    @Published var steps: [CreationStepState] = CreationStepKind.allCases.map { CreationStepState(kind: $0) }
    @Published var isRunning: Bool = false
    @Published var isRefreshingDrives: Bool = false
    @Published var progress: Double = 0
    @Published var statusText: String = "Ready"
    @Published var logs: String = ""
    @Published var errorMessage: String?
    @Published var didCompleteSuccessfully: Bool = false

    private let diskService = DiskService()
    private let dependencyService = DependencyService()
    private var creationTask: Task<Void, Never>?
    private var activeChildProcess: Process?
    private var activityToken: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    private func beginBackgroundActivity(reason: String) {
        endBackgroundActivity()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: reason
        )
    }

    private func endBackgroundActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    var selectedDrive: USBDrive? {
        guard let id = selectedDriveID else { return nil }
        return availableDrives.first { $0.id == id }
    }

    var canStart: Bool {
        selectedISO != nil && selectedDrive != nil && !isRunning && !isInstallingWimlib
    }

    init() {
        refreshDependencies()
        Task { await refreshDrives() }
        registerWorkspaceObservers()
    }

    deinit {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
    }

    private func registerWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isRunning else { return }
                    await self.refreshDrives()
                }
            }
            workspaceObservers.append(token)
        }
    }

    func refreshDependencies() {
        dependencies = dependencyService.check()
    }

    func refreshDrives() async {
        isRefreshingDrives = true
        defer { isRefreshingDrives = false }
        do {
            let drives = try await diskService.listExternalUSBDrives()
            availableDrives = drives
            if let current = selectedDriveID, !drives.contains(where: { $0.id == current }) {
                selectedDriveID = drives.first?.id
            } else if selectedDriveID == nil {
                selectedDriveID = drives.first?.id
            }
        } catch {
            appendLog("Warning: Could not list USB drives: \(error.localizedDescription)\n")
        }
    }

    func selectISO(url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            errorMessage = "Selected ISO file does not exist."
            return
        }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        selectedISO = ISOInfo(url: url, fileSize: size)
        errorMessage = nil
        didCompleteSuccessfully = false
        appendLog("Selected ISO: \(url.path) (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))\n")
    }

    func installWimlib() {
        guard let brewPath = dependencies.brewPath, !isInstallingWimlib else { return }
        isInstallingWimlib = true
        errorMessage = nil
        statusText = "Installing wimlib via Homebrew…"
        appendLog("\n$ \(brewPath) install wimlib\n")

        Task { [weak self] in
            guard let self else { return }
            self.beginBackgroundActivity(reason: "Installing wimlib via Homebrew")
            defer { self.endBackgroundActivity() }
            do {
                try await self.dependencyService.installWimlib(brewPath: brewPath) { [weak self] chunk in
                    Task { @MainActor [weak self] in
                        self?.appendLog(chunk)
                    }
                }
                self.refreshDependencies()
                if self.dependencies.hasWimlib {
                    self.statusText = "wimlib installed successfully."
                    self.appendLog("wimlib-imagex ready at \(self.dependencies.wimlibPath ?? "")\n")
                } else {
                    self.errorMessage = "Homebrew finished, but wimlib-imagex was not found."
                }
            } catch {
                self.errorMessage = "Failed to install wimlib: \(error.localizedDescription)"
                self.appendLog("Error: \(error.localizedDescription)\n")
            }
            self.isInstallingWimlib = false
        }
    }

    func startCreation() {
        guard let iso = selectedISO, let drive = selectedDrive, !isRunning else { return }

        resetSteps()
        errorMessage = nil
        didCompleteSuccessfully = false
        isRunning = true
        progress = 0
        statusText = "Starting…"
        logs = "=== Creating Bootable Windows 11 USB ===\nISO: \(iso.url.path)\nTarget: \(drive.displayTitle)\n\n"

        creationTask = Task { [weak self] in
            guard let self else { return }
            await self.runPipeline(iso: iso, drive: drive)
        }
    }

    func cancelCreation() {
        guard isRunning else { return }
        appendLog("\nCancelling operation…\n")
        statusText = "Cancelling…"
        activeChildProcess?.terminate()
        creationTask?.cancel()
    }

    private func resetSteps() {
        steps = CreationStepKind.allCases.map { CreationStepState(kind: $0) }
    }

    private func updateStep(_ kind: CreationStepKind, status: StepStatus, detail: String = "") {
        if let idx = steps.firstIndex(where: { $0.kind == kind }) {
            steps[idx].status = status
            steps[idx].detail = detail
        }
    }

    func appendLog(_ text: String) {
        logs.append(text)
        // Keep log buffer bounded for UI responsiveness
        if logs.count > 100_000 {
            logs = String(logs.suffix(80_000))
        }
    }

    private func runPipeline(iso: ISOInfo, drive: USBDrive) async {
        var mountedISOURL: URL?
        beginBackgroundActivity(reason: "Creating bootable Windows 11 USB drive")

        defer {
            Task { @MainActor [weak self] in
                self?.endBackgroundActivity()
                self?.activeChildProcess = nil
                self?.isRunning = false
                await self?.refreshDrives()
            }
        }

        do {
            // STEP 1: Format USB Drive (MS-DOS FAT32, MBR)
            try Task.checkCancellation()
            updateStep(.formatUSB, status: .running, detail: "Formatting \(drive.devicePath) as MS-DOS (FAT32) / MBR…")
            statusText = "Formatting \(drive.name) as FAT32 (MBR)…"
            progress = 0.03
            appendLog("\n[1/5] $ diskutil eraseDisk MS-DOS WIN11 MBR \(drive.devicePath)\n")

            let usbMountURL = try await diskService.formatUSBDrive(drive, volumeLabel: "WIN11") { [weak self] chunk in
                Task { @MainActor [weak self] in self?.appendLog(chunk) }
            }
            updateStep(.formatUSB, status: .completed, detail: "Mounted at \(usbMountURL.path)")
            progress = 0.08

            // STEP 2: Mount Windows 11 ISO
            try Task.checkCancellation()
            updateStep(.mountISO, status: .running, detail: "Mounting \(iso.fileName)…")
            statusText = "Mounting Windows 11 ISO…"
            appendLog("\n[2/5] $ hdiutil attach -nobrowse -readonly \(iso.url.path)\n")

            let isoMountURL = try await diskService.mountISO(at: iso.url)
            mountedISOURL = isoMountURL
            updateStep(.mountISO, status: .completed, detail: "Mounted at \(isoMountURL.path)")
            appendLog("Mounted ISO at: \(isoMountURL.path)\n")
            progress = 0.12

            // Inspect sources/install.wim to see if splitting is required (> 4 GB FAT32 limit)
            let wimURL = isoMountURL.appendingPathComponent("sources/install.wim")
            let fm = FileManager.default
            var needsSplit = false
            var wimSize: Int64 = 0

            if fm.fileExists(atPath: wimURL.path),
               let attrs = try? fm.attributesOfItem(atPath: wimURL.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value {
                wimSize = size
                // FAT32 max file size is 4,294,967,295 bytes (~4 GiB)
                if size > 4_000_000_000 {
                    needsSplit = true
                }
            }

            if needsSplit {
                refreshDependencies()
                guard dependencies.hasWimlib else {
                    throw DiskServiceError.volumeNotFound(
                        "sources/install.wim is \(ByteCountFormatter.string(fromByteCount: wimSize, countStyle: .file)) (> 4 GB FAT32 limit). Please install wimlib first using the button above."
                    )
                }
            }

            // STEP 3: Copy Installation Files (excluding install.wim if > 4 GB)
            try Task.checkCancellation()
            let copyDetail = needsSplit
                ? "Copying all files except sources/install.wim…"
                : "Copying all installation files…"
            updateStep(.copyFiles, status: .running, detail: copyDetail)
            statusText = copyDetail
            appendLog("\n[3/5] \(copyDetail)\n")

            let excludedRelPath = needsSplit ? "sources/install.wim" : nil
            let copyProgressWeight: Double = needsSplit ? 0.38 : 0.80 // 0.12 -> 0.50 (or 0.92)
            let copyBaseProgress: Double = 0.12

            try await copyDirectoryWithProgress(
                from: isoMountURL,
                to: usbMountURL,
                excludingRelativePath: excludedRelPath
            ) { [weak self] copiedBytes, totalBytes, currentFile in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let frac = totalBytes > 0 ? Double(copiedBytes) / Double(totalBytes) : 1.0
                    self.progress = copyBaseProgress + frac * copyProgressWeight
                    let copiedStr = ByteCountFormatter.string(fromByteCount: copiedBytes, countStyle: .file)
                    let totalStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                    self.statusText = "Copying \(currentFile) (\(copiedStr) / \(totalStr))"
                    self.updateStep(.copyFiles, status: .running, detail: "\(copiedStr) / \(totalStr)")
                }
            }

            updateStep(.copyFiles, status: .completed, detail: "Files copied")
            appendLog("Finished copying installation files.\n")

            // STEP 4: Split install.wim with wimlib-imagex
            try Task.checkCancellation()
            if needsSplit, let wimlibPath = dependencies.wimlibPath {
                let swmDest = usbMountURL.appendingPathComponent("sources/install.swm")
                updateStep(.splitWIM, status: .running, detail: "Splitting install.wim into 4000 MB parts…")
                statusText = "Splitting install.wim with wimlib-imagex…"
                appendLog("\n[4/5] $ \(wimlibPath) split \(wimURL.path) \(swmDest.path) 4000\n")

                try await runWimlibSplit(
                    wimlibPath: wimlibPath,
                    sourceWIM: wimURL,
                    destSWM: swmDest
                ) { [weak self] pct, line in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let pct {
                            self.progress = 0.50 + (pct / 100.0) * 0.45
                            self.statusText = "Splitting install.wim (\(Int(pct))%)…"
                            self.updateStep(.splitWIM, status: .running, detail: "\(Int(pct))% complete")
                        }
                        if !line.isEmpty {
                            self.appendLog(line)
                        }
                    }
                }
                updateStep(.splitWIM, status: .completed, detail: "Split into install.swm parts")
            } else {
                updateStep(.splitWIM, status: .skipped("Not needed (≤ 4 GB)"), detail: "install.wim fits on FAT32")
                appendLog("\n[4/5] Skipped splitting: install.wim is under 4 GB.\n")
            }

            // STEP 5: Unmount ISO & Safely Eject USB
            try Task.checkCancellation()
            updateStep(.finalize, status: .running, detail: "Unmounting ISO & ejecting USB…")
            statusText = "Unmounting ISO & ejecting USB…"
            progress = 0.96
            appendLog("\n[5/5] Finalizing…\n")

            if let isoMount = mountedISOURL {
                appendLog("$ hdiutil detach \(isoMount.path)\n")
                await diskService.detachISO(mountPoint: isoMount)
                mountedISOURL = nil
            }

            if ejectWhenDone {
                appendLog("$ diskutil eject \(drive.devicePath)\n")
                try await diskService.ejectUSB(drive) { [weak self] chunk in
                    Task { @MainActor [weak self] in self?.appendLog(chunk) }
                }
                updateStep(.finalize, status: .completed, detail: "ISO unmounted & USB safely ejected")
            } else {
                updateStep(.finalize, status: .completed, detail: "ISO unmounted (USB left mounted)")
            }

            progress = 1.0
            statusText = "Bootable Windows 11 USB is ready!"
            didCompleteSuccessfully = true
            appendLog("\n=== Done! Your bootable Windows 11 USB drive is ready. ===\n")

        } catch is CancellationError {
            if let isoMount = mountedISOURL {
                await diskService.detachISO(mountPoint: isoMount)
            }
            markRunningStepFailed("Cancelled by user")
            statusText = "Cancelled"
            errorMessage = "Operation was cancelled."
            appendLog("\nOperation cancelled.\n")
        } catch {
            if let isoMount = mountedISOURL {
                await diskService.detachISO(mountPoint: isoMount)
            }
            markRunningStepFailed(error.localizedDescription)
            statusText = "Failed"
            errorMessage = error.localizedDescription
            appendLog("\nERROR: \(error.localizedDescription)\n")
        }
    }

    private func markRunningStepFailed(_ reason: String) {
        for i in steps.indices {
            if case .running = steps[i].status {
                steps[i].status = .failed(reason)
                steps[i].detail = reason
            }
        }
    }

    private func copyDirectoryWithProgress(
        from sourceRoot: URL,
        to destRoot: URL,
        excludingRelativePath: String?,
        onProgress: @escaping @Sendable (Int64, Int64, String) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            guard let enumerator = fm.enumerator(
                at: sourceRoot,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: nil
            ) else {
                throw DiskServiceError.volumeNotFound("Could not enumerate files in mounted ISO.")
            }

            var directories: [String] = []
            var files: [(relativePath: String, sourceURL: URL, size: Int64)] = []
            var totalBytes: Int64 = 0

            let rootPath = sourceRoot.standardizedFileURL.path
            let excludedLower = excludingRelativePath?.lowercased()

            while let item = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                let itemPath = item.standardizedFileURL.path
                guard itemPath.hasPrefix(rootPath) else { continue }
                var rel = String(itemPath.dropFirst(rootPath.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
                if rel.isEmpty { continue }

                if let excludedLower, rel.lowercased() == excludedLower {
                    continue
                }

                let values = try item.resourceValues(forKeys: Set(keys))
                if values.isDirectory == true {
                    directories.append(rel)
                } else {
                    let size = Int64(values.fileSize ?? 0)
                    files.append((rel, item, size))
                    totalBytes += size
                }
            }

            // Create all directories first
            for dirRel in directories {
                try Task.checkCancellation()
                let destDir = destRoot.appendingPathComponent(dirRel)
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            }

            // Stream-copy each file in 4 MB chunks inside autoreleasepool for fast throughput & clean cancellation
            let chunkSize = 4 * 1024 * 1024
            var copiedBytes: Int64 = 0
            var lastReport = Date.distantPast

            for file in files {
                try Task.checkCancellation()
                let destFile = destRoot.appendingPathComponent(file.relativePath)
                let parentDir = destFile.deletingLastPathComponent()
                if !fm.fileExists(atPath: parentDir.path) {
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                }
                if fm.fileExists(atPath: destFile.path) {
                    try fm.removeItem(at: destFile)
                }
                fm.createFile(atPath: destFile.path, contents: nil)

                let reader = try FileHandle(forReadingFrom: file.sourceURL)
                let writer = try FileHandle(forWritingTo: destFile)
                defer {
                    try? reader.close()
                    try? writer.close()
                }

                while true {
                    try Task.checkCancellation()
                    let bytesRead: Int = try autoreleasepool {
                        let data = try reader.read(upToCount: chunkSize) ?? Data()
                        if data.isEmpty { return 0 }
                        try writer.write(contentsOf: data)
                        return data.count
                    }
                    if bytesRead == 0 { break }
                    copiedBytes += Int64(bytesRead)

                    let now = Date()
                    if now.timeIntervalSince(lastReport) >= 0.2 {
                        lastReport = now
                        onProgress(copiedBytes, totalBytes, file.relativePath)
                    }
                }
            }

            onProgress(copiedBytes, totalBytes, "Complete")
        }.value
    }

    private func runWimlibSplit(
        wimlibPath: String,
        sourceWIM: URL,
        destSWM: URL,
        onProgress: @escaping @Sendable (Double?, String) -> Void
    ) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wimlibPath)
        process.arguments = ["split", sourceWIM.path, destSWM.path, "4000"]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        activeChildProcess = process

        final class ProgressThrottle: @unchecked Sendable {
            private let lock = NSLock()
            private var lastEmitTime = Date.distantPast
            private var lastReportedPct: Int = -1

            func shouldEmit(parsedPct: Double?) -> Bool {
                let now = Date()
                lock.lock()
                defer { lock.unlock() }
                let intPct = parsedPct.map { Int($0) } ?? lastReportedPct
                let pctChanged = intPct != lastReportedPct
                if pctChanged || now.timeIntervalSince(lastEmitTime) >= 0.25 {
                    lastEmitTime = now
                    lastReportedPct = intPct
                    return true
                }
                return false
            }
        }

        let percentRegex = try? NSRegularExpression(pattern: #"\((\d+)%\)"#)
        let throttle = ProgressThrottle()

        let handleChunk: @Sendable (Data) -> Void = { data in
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            var parsedPct: Double?
            if let regex = percentRegex {
                let nsText = text as NSString
                let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                if let last = matches.last, last.numberOfRanges > 1 {
                    let numStr = nsText.substring(with: last.range(at: 1))
                    parsedPct = Double(numStr)
                }
            }

            guard throttle.shouldEmit(parsedPct: parsedPct) else { return }
            // Keep only the latest carriage-return line so logs stay compact
            let lines = text.components(separatedBy: CharacterSet(charactersIn: "\r\n")).filter { !$0.isEmpty }
            let summaryLine = lines.last.map { $0 + "\n" } ?? ""
            onProgress(parsedPct, summaryLine)
        }

        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                handleChunk(handle.availableData)
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                handleChunk(handle.availableData)
            }
            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                handleChunk(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                handleChunk(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                continuation.resume(returning: proc.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }

        activeChildProcess = nil
        try Task.checkCancellation()

        guard exitCode == 0 else {
            throw DiskServiceError.commandFailed(
                command: "wimlib-imagex split",
                exitCode: exitCode,
                message: "See log output for details."
            )
        }
    }
}
