import Foundation

enum DiskServiceError: LocalizedError {
    case commandFailed(command: String, exitCode: Int32, message: String)
    case parseFailed(String)
    case volumeNotFound(String)
    case unsafeDisk(String)

    var errorDescription: String? {
        switch self {
        case let .commandFailed(command, exitCode, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(command) failed (exit \(exitCode)): \(trimmed.isEmpty ? "Unknown error" : trimmed)"
        case let .parseFailed(msg):
            return "Failed to parse system output: \(msg)"
        case let .volumeNotFound(msg):
            return msg
        case let .unsafeDisk(disk):
            return "Refused to erase internal or non-external disk: \(disk)"
        }
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

enum ProcessRunner {
    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                if let environment {
                    var env = ProcessInfo.processInfo.environment
                    for (k, v) in environment {
                        env[k] = v
                    }
                    process.environment = env
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdoutBuffer = LockedDataBuffer()
                let stderrBuffer = LockedDataBuffer()

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    stdoutBuffer.append(data)
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        onOutput?(text)
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    stderrBuffer.append(data)
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        onOutput?(text)
                    }
                }

                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                    stdoutBuffer.append(remainingOut)
                    stderrBuffer.append(remainingErr)
                    let finalOut = String(data: stdoutBuffer.snapshot(), encoding: .utf8) ?? ""
                    let finalErr = String(data: stderrBuffer.snapshot(), encoding: .utf8) ?? ""

                    if !remainingOut.isEmpty, let text = String(data: remainingOut, encoding: .utf8) {
                        onOutput?(text)
                    }
                    if !remainingErr.isEmpty, let text = String(data: remainingErr, encoding: .utf8) {
                        onOutput?(text)
                    }

                    continuation.resume(returning: ProcessResult(
                        exitCode: proc.terminationStatus,
                        stdout: finalOut,
                        stderr: finalErr
                    ))
                }

                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            // Task cancellation is also checked by callers; child process cleanup
            // is handled explicitly when running cancellable long-lived commands.
        }
    }

    static func runData(executable: String, arguments: [String]) async throws -> (Int32, Data, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBuffer = LockedDataBuffer()
            let stderrBuffer = LockedDataBuffer()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                stdoutBuffer.append(handle.availableData)
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                stderrBuffer.append(handle.availableData)
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                stdoutBuffer.append(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                stderrBuffer.append(stderrPipe.fileHandleForReading.readDataToEndOfFile())

                let out = stdoutBuffer.snapshot()
                let err = String(data: stderrBuffer.snapshot(), encoding: .utf8) ?? ""

                continuation.resume(returning: (proc.terminationStatus, out, err))
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

struct DiskService {
    func listExternalUSBDrives() async throws -> [USBDrive] {
        let (exitCode, data, stderr) = try await ProcessRunner.runData(
            executable: "/usr/sbin/diskutil",
            arguments: ["list", "-plist", "external", "physical"]
        )
        guard exitCode == 0 else {
            throw DiskServiceError.commandFailed(command: "diskutil list", exitCode: exitCode, message: stderr)
        }

        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return []
        }

        let wholeDisks = plist["WholeDisks"] as? [String] ?? []
        let allDisks = plist["AllDisksAndPartitions"] as? [[String: Any]] ?? []

        // Map diskId -> volume names on that disk
        var volumesByDisk: [String: [String]] = [:]
        for entry in allDisks {
            guard let diskId = entry["DeviceIdentifier"] as? String else { continue }
            var names: [String] = []
            if let vol = entry["VolumeName"] as? String, !vol.isEmpty {
                names.append(vol)
            }
            if let partitions = entry["Partitions"] as? [[String: Any]] {
                for part in partitions {
                    if let vol = part["VolumeName"] as? String, !vol.isEmpty {
                        names.append(vol)
                    }
                }
            }
            volumesByDisk[diskId] = names
        }

        var drives: [USBDrive] = []
        for diskId in wholeDisks {
            if let drive = try? await inspectExternalDisk(diskId: diskId, volumeNames: volumesByDisk[diskId] ?? []) {
                drives.append(drive)
            }
        }
        return drives.sorted { $0.id < $1.id }
    }

    private func inspectExternalDisk(diskId: String, volumeNames: [String]) async throws -> USBDrive? {
        let (exitCode, data, _) = try await ProcessRunner.runData(
            executable: "/usr/sbin/diskutil",
            arguments: ["info", "-plist", diskId]
        )
        guard exitCode == 0,
              let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }

        // Strict safety guard: never include internal disks
        let isInternal = (info["Internal"] as? Bool) ?? true
        if isInternal { return nil }

        let totalSize = (info["TotalSize"] as? NSNumber)?.int64Value ?? 0
        if totalSize <= 0 { return nil }

        let mediaName = (info["MediaName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ioName = (info["IORegistryEntryName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (mediaName?.isEmpty == false ? mediaName! : nil)
            ?? (ioName?.isEmpty == false ? ioName! : nil)
            ?? "External Drive"

        let busProtocol = (info["BusProtocol"] as? String) ?? "External"

        return USBDrive(
            id: diskId,
            devicePath: "/dev/\(diskId)",
            name: name,
            totalSize: totalSize,
            busProtocol: busProtocol,
            volumeNames: volumeNames
        )
    }

    func verifyExternalDisk(_ drive: USBDrive) async throws {
        let (exitCode, data, stderr) = try await ProcessRunner.runData(
            executable: "/usr/sbin/diskutil",
            arguments: ["info", "-plist", drive.id]
        )
        guard exitCode == 0,
              let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw DiskServiceError.commandFailed(command: "diskutil info", exitCode: exitCode, message: stderr)
        }
        let isInternal = (info["Internal"] as? Bool) ?? true
        if isInternal {
            throw DiskServiceError.unsafeDisk(drive.devicePath)
        }
    }

    /// Formats the USB drive as MS-DOS (FAT32) with MBR scheme, matching the tutorial.
    /// Force-unmounts the disk first (and retries on -69888) so Spotlight/Finder handles don't block eraseDisk.
    /// Returns the mounted volume URL (e.g. /Volumes/WIN11).
    func formatUSBDrive(
        _ drive: USBDrive,
        volumeLabel: String = "WIN11",
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        try await verifyExternalDisk(drive)

        var lastResult: ProcessResult?
        let maxAttempts = 3

        for attempt in 1...maxAttempts {
            // Force-unmount any mounted volumes on the whole disk before erasing
            onOutput("$ diskutil unmountDisk force \(drive.devicePath)\n")
            _ = try? await ProcessRunner.run(
                executable: "/usr/sbin/diskutil",
                arguments: ["unmountDisk", "force", drive.devicePath],
                onOutput: onOutput
            )

            // Brief pause so macOS releases file handles cleanly
            try await Task.sleep(nanoseconds: 500_000_000)

            let result = try await ProcessRunner.run(
                executable: "/usr/sbin/diskutil",
                arguments: ["eraseDisk", "MS-DOS", volumeLabel, "MBR", drive.devicePath],
                onOutput: onOutput
            )
            lastResult = result

            if result.exitCode == 0 {
                break
            }

            let combined = "\(result.stdout)\n\(result.stderr)"
            let isUnmountBusy = combined.contains("-69888") || combined.localizedCaseInsensitiveContains("Couldn't unmount disk")
            if isUnmountBusy && attempt < maxAttempts {
                onOutput("Disk was busy (-69888); retrying force-unmount and format (attempt \(attempt + 1)/\(maxAttempts))…\n")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }

            let msg = result.stderr.isEmpty ? result.stdout : result.stderr
            if isUnmountBusy {
                throw DiskServiceError.commandFailed(
                    command: "diskutil eraseDisk",
                    exitCode: result.exitCode,
                    message: "\(msg.trimmingCharacters(in: .whitespacesAndNewlines)) — Close any Finder windows or apps using the USB drive (or unplug and replug it) and try again."
                )
            }
            throw DiskServiceError.commandFailed(
                command: "diskutil eraseDisk",
                exitCode: result.exitCode,
                message: msg
            )
        }

        if let lastResult, lastResult.exitCode != 0 {
            throw DiskServiceError.commandFailed(
                command: "diskutil eraseDisk",
                exitCode: lastResult.exitCode,
                message: lastResult.stderr.isEmpty ? lastResult.stdout : lastResult.stderr
            )
        }

        // Wait briefly for macOS to finish mounting the newly formatted volume
        for _ in 0..<10 {
            if let mountURL = try? await findFirstMountPoint(forWholeDisk: drive.id) {
                return mountURL
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        throw DiskServiceError.volumeNotFound("Formatted \(drive.devicePath), but could not locate its mounted volume.")
    }

    private func findFirstMountPoint(forWholeDisk diskId: String) async throws -> URL? {
        let (exitCode, data, _) = try await ProcessRunner.runData(
            executable: "/usr/sbin/diskutil",
            arguments: ["list", "-plist", diskId]
        )
        guard exitCode == 0,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let allDisks = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return nil
        }

        for entry in allDisks {
            if let mp = entry["MountPoint"] as? String, !mp.isEmpty {
                return URL(fileURLWithPath: mp)
            }
            if let partitions = entry["Partitions"] as? [[String: Any]] {
                for part in partitions {
                    if let mp = part["MountPoint"] as? String, !mp.isEmpty {
                        return URL(fileURLWithPath: mp)
                    }
                }
            }
        }
        return nil
    }

    func mountISO(at isoURL: URL) async throws -> URL {
        let (exitCode, data, stderr) = try await ProcessRunner.runData(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", isoURL.path]
        )
        guard exitCode == 0 else {
            throw DiskServiceError.commandFailed(command: "hdiutil attach", exitCode: exitCode, message: stderr)
        }

        // hdiutil sometimes prints a warning before the XML plist header; locate <?xml
        let plistData: Data
        if let xmlRange = data.range(of: Data("<?xml".utf8)) {
            plistData = data.subdata(in: xmlRange.lowerBound..<data.endIndex)
        } else {
            plistData = data
        }

        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw DiskServiceError.parseFailed("Could not read hdiutil mount output.")
        }

        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                return URL(fileURLWithPath: mountPoint)
            }
        }

        throw DiskServiceError.volumeNotFound("ISO attached, but no mount point was returned.")
    }

    func detachISO(mountPoint: URL) async {
        _ = try? await ProcessRunner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["detach", mountPoint.path]
        )
        // If still mounted, try force detach
        if FileManager.default.fileExists(atPath: mountPoint.path) {
            _ = try? await ProcessRunner.run(
                executable: "/usr/bin/hdiutil",
                arguments: ["detach", "-force", mountPoint.path]
            )
        }
    }

    func ejectUSB(_ drive: USBDrive, onOutput: (@Sendable (String) -> Void)? = nil) async throws {
        let result = try await ProcessRunner.run(
            executable: "/usr/sbin/diskutil",
            arguments: ["eject", drive.devicePath],
            onOutput: onOutput
        )
        guard result.exitCode == 0 else {
            throw DiskServiceError.commandFailed(
                command: "diskutil eject",
                exitCode: result.exitCode,
                message: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
    }
}
