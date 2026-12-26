import Foundation

struct DependencyStatus: Equatable {
    var wimlibPath: String?
    var brewPath: String?

    var hasWimlib: Bool { wimlibPath != nil }
    var hasBrew: Bool { brewPath != nil }
}

struct DependencyService {
    private static let wimlibCandidates = [
        "/opt/homebrew/bin/wimlib-imagex",
        "/usr/local/bin/wimlib-imagex",
        "/opt/local/bin/wimlib-imagex"
    ]

    private static let brewCandidates = [
        "/opt/homebrew/bin/brew",
        "/usr/local/bin/brew"
    ]

    func check() -> DependencyStatus {
        let fm = FileManager.default
        let wimlib = Self.wimlibCandidates.first { fm.isExecutableFile(atPath: $0) }
            ?? findInPath("wimlib-imagex")
        let brew = Self.brewCandidates.first { fm.isExecutableFile(atPath: $0) }
            ?? findInPath("brew")
        return DependencyStatus(wimlibPath: wimlib, brewPath: brew)
    }

    private func findInPath(_ binary: String) -> String? {
        guard let pathEnv = ProcessInfo.processInfo.environment["PATH"] else { return nil }
        let fm = FileManager.default
        for dir in pathEnv.split(separator: ":") {
            let full = "\(dir)/\(binary)"
            if fm.isExecutableFile(atPath: full) {
                return full
            }
        }
        return nil
    }

    func installWimlib(
        brewPath: String,
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws {
        let env = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_AUTO_UPDATE": "1"
        ]
        let result = try await ProcessRunner.run(
            executable: brewPath,
            arguments: ["install", "wimlib"],
            environment: env,
            onOutput: onOutput
        )
        guard result.exitCode == 0 else {
            throw DiskServiceError.commandFailed(
                command: "brew install wimlib",
                exitCode: result.exitCode,
                message: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
    }
}
