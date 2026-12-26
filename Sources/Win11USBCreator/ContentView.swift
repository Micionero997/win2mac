import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var engine = USBCreatorEngine()
    @State private var showDownloaderSheet = false
    @State private var showEraseConfirmation = false
    @State private var showLogs = false
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            headerView

            Divider()

            ScrollView {
                VStack(spacing: 14) {
                    if !engine.dependencies.hasWimlib {
                        dependencyBanner
                    }

                    isoSection
                    usbSection
                    progressSection

                    if showLogs {
                        logConsoleSection
                    }
                }
                .padding(18)
            }

            Divider()

            footerView
        }
        .frame(minWidth: 660, idealWidth: 700, minHeight: 620, idealHeight: 680)
        .sheet(isPresented: $showDownloaderSheet) {
            ISODownloaderView { downloadedURL in
                engine.selectISO(url: downloadedURL)
            }
        }
        .confirmationDialog(
            "Erase USB Drive & Create Bootable Windows 11 Installer?",
            isPresented: $showEraseConfirmation,
            titleVisibility: .visible
        ) {
            Button("Erase & Create USB", role: .destructive) {
                engine.startCreation()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let drive = engine.selectedDrive {
                Text("ALL DATA on \"\(drive.name)\" (\(drive.formattedSize), \(drive.devicePath)) will be permanently erased and formatted as MS-DOS (FAT32) with MBR scheme.")
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.blue, Color.cyan.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 44, height: 44)
                Image(systemName: "externaldrive.badge.plus")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Windows 11 USB Creator")
                    .font(.title2.weight(.semibold))
                Text("FAT32 / MBR bootable installer for PC with automatic install.wim splitting")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if engine.dependencies.hasWimlib {
                Label("wimlib Ready", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.bar)
    }

    // MARK: - Dependency Banner

    private var dependencyBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("wimlib is required to split install.wim (> 4 GB)")
                    .font(.subheadline.weight(.semibold))
                if engine.dependencies.hasBrew {
                    Text("Homebrew is detected. Click Install to run `brew install wimlib` automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Install Homebrew from brew.sh, then run `brew install wimlib` in Terminal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if engine.dependencies.hasBrew {
                if engine.isInstallingWimlib {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Install wimlib") {
                        showLogs = true
                        engine.installWimlib()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            } else {
                Button("Open brew.sh") {
                    if let url = URL(string: "https://brew.sh") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Step 1: ISO Selection

    private var isoSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: engine.selectedISO == nil ? "opticaldisc" : "opticaldisc.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(engine.selectedISO == nil ? Color.secondary : Color.blue)

                    if let iso = engine.selectedISO {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(iso.fileName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("\(iso.formattedSize) — \(iso.url.deletingLastPathComponent().path)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No Windows 11 ISO selected")
                                .font(.subheadline.weight(.medium))
                            Text("Download directly from Microsoft, select an existing .iso, or drag & drop one here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()
                }

                HStack(spacing: 10) {
                    Button {
                        showDownloaderSheet = true
                    } label: {
                        Label("Download Windows 11 ISO", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.isRunning)

                    Button {
                        openISOPanel()
                    } label: {
                        Label("Select .iso…", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .disabled(engine.isRunning)

                    Spacer()
                }
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.clear,
                        style: StrokeStyle(lineWidth: 2, dash: [6])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleISODrop(providers: providers)
            }
        } label: {
            Label("1. Windows 11 ISO Image", systemImage: "1.circle.fill")
                .font(.headline)
        }
    }

    // MARK: - Step 2: USB Drive Selection

    private var usbSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if engine.availableDrives.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "externaldrive.badge.questionmark")
                                .foregroundStyle(.secondary)
                            Text("No external USB drives detected. Plug in an 8 GB+ USB flash drive.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    } else {
                        Picker("Target USB Drive", selection: $engine.selectedDriveID) {
                            ForEach(engine.availableDrives) { drive in
                                Text(drive.displayTitle).tag(Optional(drive.id))
                            }
                        }
                        .labelsHidden()
                        .disabled(engine.isRunning)
                    }

                    Button {
                        Task { await engine.refreshDrives() }
                    } label: {
                        if engine.isRefreshingDrives {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(engine.isRunning || engine.isRefreshingDrives)
                }

                if let drive = engine.selectedDrive {
                    HStack(spacing: 12) {
                        Label(drive.busProtocol, systemImage: "cable.connector")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label(drive.devicePath, systemImage: "internaldrive")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)

                        if !drive.isLargeEnough {
                            Label("Drive is smaller than 8 GB", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.red)
                        }

                        Spacer()

                        Toggle("Eject USB when finished", isOn: $engine.ejectWhenDone)
                            .font(.caption)
                            .disabled(engine.isRunning)
                    }
                }
            }
            .padding(6)
        } label: {
            Label("2. Target USB Drive (External Only)", systemImage: "2.circle.fill")
                .font(.headline)
        }
    }

    // MARK: - Step 3: Creation Pipeline Progress

    private var progressSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(engine.steps) { step in
                        HStack(spacing: 10) {
                            stepIcon(for: step.status)
                                .frame(width: 18)

                            Text(step.kind.title)
                                .font(.subheadline.weight(isStepActive(step.status) ? .semibold : .regular))

                            Spacer()

                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(engine.statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                        Spacer()
                        if engine.isRunning || engine.didCompleteSuccessfully {
                            Text("\(Int((engine.progress * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: engine.progress)
                        .progressViewStyle(.linear)
                }

                if let err = engine.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(6)
        } label: {
            Label("3. Creation Progress", systemImage: "3.circle.fill")
                .font(.headline)
        }
    }

    // MARK: - Log Console

    private var logConsoleSection: some View {
        GroupBox {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(engine.logs.isEmpty ? "No output yet." : engine.logs)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .id("logBottom")
                }
                .frame(height: 150)
                .onChange(of: engine.logs) { _, _ in
                    proxy.scrollTo("logBottom", anchor: .bottom)
                }
            }
        } label: {
            HStack {
                Label("Command Output", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Copy Logs") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(engine.logs, forType: .string)
                }
                .controlSize(.mini)
            }
        }
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showLogs.toggle()
                }
            } label: {
                Label(showLogs ? "Hide Logs" : "Show Logs", systemImage: "terminal")
            }
            .buttonStyle(.borderless)

            Spacer()

            if engine.isRunning {
                Button("Cancel", role: .destructive) {
                    engine.cancelCreation()
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    showEraseConfirmation = true
                } label: {
                    Label("Create Bootable USB", systemImage: "bolt.fill")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!engine.canStart)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Helpers

    private var statusColor: Color {
        if engine.errorMessage != nil { return .red }
        if engine.didCompleteSuccessfully { return .green }
        return .secondary
    }

    private func isStepActive(_ status: StepStatus) -> Bool {
        if case .running = status { return true }
        return false
    }

    @ViewBuilder
    private func stepIcon(for status: StepStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.tertiary)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .skipped:
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private func openISOPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Select a Windows 11 .iso disk image"
        if let isoType = UTType(filenameExtension: "iso") {
            panel.allowedContentTypes = [isoType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            engine.selectISO(url: url)
        }
    }

    private func handleISODrop(providers: [NSItemProvider]) -> Bool {
        guard !engine.isRunning, let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.pathExtension.lowercased() == "iso" else { return }
            Task { @MainActor in
                engine.selectISO(url: url)
            }
        }
        return true
    }
}
