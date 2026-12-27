import AppKit
import SwiftUI
import WebKit

@MainActor
final class ISODownloaderModel: NSObject, ObservableObject {
    static let microsoftDownloadURL = URL(string: "https://www.microsoft.com/en-us/software-download/windows11")!

    @Published var isLoadingPage: Bool = true
    @Published var canGoBack: Bool = false
    @Published var currentURLString: String = microsoftDownloadURL.absoluteString
    @Published var destinationFolder: URL

    @Published var isDownloading: Bool = false
    @Published var downloadFileName: String = ""
    @Published var downloadFraction: Double = 0
    @Published var bytesReceived: Int64 = 0
    @Published var bytesExpected: Int64 = 0
    @Published var downloadSpeedBytesPerSec: Double = 0
    @Published var downloadError: String?

    weak var webView: WKWebView?
    private var activeDownload: WKDownload?
    private var activeDestinationURL: URL?
    private var activityToken: NSObjectProtocol?
    private var progressObservations: [NSKeyValueObservation] = []
    private var lastUIUpdateTime = Date.distantPast
    private var lastSpeedSampleTime = Date()
    private var lastSpeedSampleBytes: Int64 = 0

    var onDownloaded: ((URL) -> Void)?

    override init() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        self.destinationFolder = downloads
        super.init()
    }

    func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.directoryURL = destinationFolder
        if panel.runModal() == .OK, let url = panel.url {
            destinationFolder = url
        }
    }

    func goBack() {
        webView?.goBack()
    }

    func reload() {
        webView?.reload()
    }

    func goHome() {
        webView?.load(URLRequest(url: Self.microsoftDownloadURL))
    }

    func cancelDownload() {
        activeDownload?.cancel { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cleanupDownloadState()
            }
        }
        if let url = activeDestinationURL {
            try? FileManager.default.removeItem(at: url)
        }
        cleanupDownloadState()
    }

    private func cleanupDownloadState() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        progressObservations.removeAll()
        activeDownload = nil
        activeDestinationURL = nil
        isDownloading = false
        downloadFraction = 0
        bytesReceived = 0
        bytesExpected = 0
        downloadSpeedBytesPerSec = 0
    }

    private func attachDownload(_ download: WKDownload) {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
        }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Downloading Windows 11 ISO"
        )
        download.delegate = self
        activeDownload = download
        isDownloading = true
        downloadError = nil
        downloadFraction = 0
        bytesReceived = 0
        bytesExpected = 0
        downloadSpeedBytesPerSec = 0
        lastUIUpdateTime = Date.distantPast
        lastSpeedSampleTime = Date()
        lastSpeedSampleBytes = 0

        let progress = download.progress
        progressObservations.removeAll()

        let obs = progress.observe(\.completedUnitCount, options: [.new]) { [weak self] prog, _ in
            let completed = prog.completedUnitCount
            let total = prog.totalUnitCount
            let fraction = prog.fractionCompleted
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastUIUpdateTime) >= 0.25 || fraction >= 1.0 else { return }
                self.lastUIUpdateTime = now
                self.downloadFraction = fraction
                self.bytesReceived = completed
                self.bytesExpected = total

                let dt = now.timeIntervalSince(self.lastSpeedSampleTime)
                if dt >= 0.5 {
                    let delta = completed - self.lastSpeedSampleBytes
                    self.downloadSpeedBytesPerSec = max(0, Double(delta) / dt)
                    self.lastSpeedSampleTime = now
                    self.lastSpeedSampleBytes = completed
                }
            }
        }
        progressObservations = [obs]
    }
}

extension ISODownloaderModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoadingPage = true
        canGoBack = webView.canGoBack
        if let url = webView.url {
            currentURLString = url.absoluteString
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoadingPage = false
        canGoBack = webView.canGoBack
        if let url = webView.url {
            currentURLString = url.absoluteString
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoadingPage = false
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        if let url = navigationAction.request.url, url.pathExtension.lowercased() == "iso" {
            decisionHandler(.download, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let filename = navigationResponse.response.suggestedFilename?.lowercased() ?? ""
        let mime = navigationResponse.response.mimeType?.lowercased() ?? ""
        if !navigationResponse.canShowMIMEType
            || filename.hasSuffix(".iso")
            || mime == "application/octet-stream"
            || mime == "application/x-iso9660-image" {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        attachDownload(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        attachDownload(download)
    }

    // Handle target="_blank" links in the same webView so download buttons work seamlessly
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

extension ISODownloaderModel: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let safeName = suggestedFilename.isEmpty ? "Windows11.iso" : suggestedFilename
        downloadFileName = safeName

        let fm = FileManager.default
        var target = destinationFolder.appendingPathComponent(safeName)
        if fm.fileExists(atPath: target.path) {
            let base = target.deletingPathExtension().lastPathComponent
            let ext = target.pathExtension
            var counter = 1
            while fm.fileExists(atPath: target.path) {
                let candidate = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
                target = destinationFolder.appendingPathComponent(candidate)
                counter += 1
            }
        }

        activeDestinationURL = target
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let savedURL = activeDestinationURL
        cleanupDownloadState()
        if let savedURL {
            onDownloaded?(savedURL)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let nsError = error as NSError
        // Ignore user-initiated cancellation error
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            cleanupDownloadState()
            return
        }
        downloadError = "Download failed: \(error.localizedDescription)"
        cleanupDownloadState()
    }
}

private struct MicrosoftWebViewRepresentable: NSViewRepresentable {
    @ObservedObject var model: ISODownloaderModel

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        // Standard macOS Safari UA so Microsoft serves the direct ISO download section
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        model.webView = webView
        webView.load(URLRequest(url: ISODownloaderModel.microsoftDownloadURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct ISODownloaderView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ISODownloaderModel()
    let onISOSelected: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                Button {
                    model.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!model.canGoBack)
                .help("Back")

                Button {
                    model.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload")

                Button {
                    model.goHome()
                } label: {
                    Image(systemName: "house")
                }
                .help("Microsoft Windows 11 Download Page")

                VStack(alignment: .leading, spacing: 1) {
                    Text("Download Official Windows 11 ISO")
                        .font(.headline)
                    Text("Select \"Windows 11 (multi-edition ISO for x64 devices)\", pick your language, then click 64-bit Download.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    model.chooseDestinationFolder()
                } label: {
                    Label("Save to: \(model.destinationFolder.lastPathComponent)", systemImage: "folder")
                        .font(.caption)
                }
                .disabled(model.isDownloading)

                Button("Close") {
                    if model.isDownloading {
                        model.cancelDownload()
                    }
                    dismiss()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            // Active download progress banner
            if model.isDownloading {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                        Text("Downloading \(model.downloadFileName)…")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(downloadStatsText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("Cancel", role: .destructive) {
                            model.cancelDownload()
                        }
                        .controlSize(.small)
                    }
                    ProgressView(value: model.downloadFraction)
                        .progressViewStyle(.linear)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.blue.opacity(0.08))

                Divider()
            }

            if let err = model.downloadError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                    Spacer()
                    Button("Dismiss") { model.downloadError = nil }
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            // Embedded Microsoft page
            ZStack {
                MicrosoftWebViewRepresentable(model: model)
                if model.isLoadingPage {
                    ProgressView("Loading Microsoft Download Page…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .frame(minWidth: 920, minHeight: 680)
        .onAppear {
            model.onDownloaded = { url in
                onISOSelected(url)
                dismiss()
            }
        }
    }

    private var downloadStatsText: String {
        let recv = ByteCountFormatter.string(fromByteCount: model.bytesReceived, countStyle: .file)
        let speed = model.downloadSpeedBytesPerSec > 0
            ? " • \(ByteCountFormatter.string(fromByteCount: Int64(model.downloadSpeedBytesPerSec), countStyle: .file))/s"
            : ""
        if model.bytesExpected > 0 {
            let total = ByteCountFormatter.string(fromByteCount: model.bytesExpected, countStyle: .file)
            let pct = Int((model.downloadFraction * 100).rounded())
            return "\(pct)% (\(recv) / \(total))\(speed)"
        }
        return "\(recv)\(speed)"
    }
}
