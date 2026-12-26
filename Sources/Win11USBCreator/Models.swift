import Foundation

struct USBDrive: Identifiable, Hashable {
    let id: String // e.g., "disk4"
    let devicePath: String // e.g., "/dev/disk4"
    let name: String // e.g., "SanDisk Ultra"
    let totalSize: Int64
    let busProtocol: String // e.g., "USB"
    let volumeNames: [String]

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    var displayTitle: String {
        let volSuffix = volumeNames.isEmpty ? "" : " (\(volumeNames.joined(separator: ", ")))"
        return "\(name) — \(formattedSize) [\(id)]\(volSuffix)"
    }

    var isLargeEnough: Bool {
        // Windows 11 ISO needs at least an 8 GB USB drive (~7.2 GB usable)
        totalSize >= 7_000_000_000
    }
}

enum StepStatus: Equatable {
    case pending
    case running
    case completed
    case skipped(String)
    case failed(String)
}

enum CreationStepKind: Int, CaseIterable, Identifiable {
    case formatUSB = 0
    case mountISO
    case copyFiles
    case splitWIM
    case finalize

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .formatUSB: return "Format USB Drive (FAT32 / MBR)"
        case .mountISO: return "Mount Windows 11 ISO"
        case .copyFiles: return "Copy Installation Files"
        case .splitWIM: return "Split install.wim (< 4 GB)"
        case .finalize: return "Unmount ISO & Eject USB"
        }
    }
}

struct CreationStepState: Identifiable, Equatable {
    let kind: CreationStepKind
    var status: StepStatus = .pending
    var detail: String = ""

    var id: Int { kind.id }
}

struct ISOInfo: Equatable {
    let url: URL
    let fileSize: Int64

    var fileName: String { url.lastPathComponent }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

struct ProcessResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}
