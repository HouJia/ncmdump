import AppKit
import AVKit
import Darwin
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private let productName = "音乐解密转换"

private let inputExtensions: Set<String> = {
    guard let manifest = Bundle.main.url(forResource: "formats", withExtension: "json"),
          let data = try? Data(contentsOf: manifest),
          let formats = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
    return Set(formats.values.joined())
}()

struct MediaInfo: Decodable {
    let id: String
    let format: String
    let tags: [String: String]
    let cover: Bool
    let coverEditable: Bool
    let sampleRate: String?
    let channels: Int
    let duration: Double?
    let outputName: String?
    let coverPending: Bool?

    enum CodingKeys: String, CodingKey {
        case id, format, tags, cover, channels, duration
        case sampleRate = "sample_rate", outputName = "output_name", coverPending = "cover_pending"
        case coverEditable = "cover_editable"
    }
}

struct NoticeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Backend {
    let process: Process
    let root: URL

    static func start() throws -> Self {
        guard let resources = Bundle.main.resourceURL else { throw NoticeError(message: "应用资源不存在。") }
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw NoticeError(message: "需要本机的 Python 3。请安装 Apple 命令行开发工具。")
        }
        let bundledCLI = resources.appendingPathComponent("ncmdump")
        let qqCLI = resources.appendingPathComponent("qmc-decode")
        let server = resources.appendingPathComponent("server.py")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = python
        process.arguments = [server.path, "--engine", bundledCLI.path, "--qq-engine", qqCLI.path, "--port", "0"]
        process.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1"]
        process.standardOutput = pipe
        process.standardError = FileHandle.standardError
        try process.run()
        do {
            var buffer = Data()
            while buffer.count < 256, let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
                if byte == Data([10]) { break }
                buffer.append(byte)
            }
            let line = String(decoding: buffer, as: UTF8.self)
            guard let address = line.split(separator: " ").last, let url = URL(string: String(address)),
                  url.host == "127.0.0.1", url.port != nil else {
                throw NoticeError(message: "本机媒体引擎启动失败。请检查 FFmpeg 和 FFprobe 是否可用。")
            }
            return Self(process: process, root: url)
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
    }

    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: root.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    func submit(_ url: URL, file: URL? = nil) async throws -> MediaInfo {
        var request = URLRequest(url: url, timeoutInterval: 200)
        request.httpMethod = "POST"
        let result: (Data, URLResponse)
        if let file {
            result = try await URLSession.shared.upload(for: request, fromFile: file)
        } else {
            result = try await URLSession.shared.data(for: request)
        }
        try Self.validate(result.1, body: result.0)
        return try JSONDecoder().decode(MediaInfo.self, from: result.0)
    }

    static func validate(_ response: URLResponse, body: Data = Data()) throws {
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            let value = (try? JSONDecoder().decode([String: String].self, from: body))?["error"]
            throw NoticeError(message: value ?? "本机处理失败，请重试。")
        }
    }

    func download(_ path: String, to directory: URL, name: String) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: endpoint(path))
        try Self.validate(response)
        let target = directory.appendingPathComponent(name)
        let staged = directory.appendingPathComponent(".media-export-\(UUID().uuidString).partial")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: temporary, to: staged)
        do {
            // linkItem 必须以不存在的目标发布。同卷原子操作，遇同名保留旧文件。
            try fm.linkItem(at: staged, to: target)
        } catch {
            if fm.fileExists(atPath: target.path) {
                throw NoticeError(message: "目标已有同名文件，请换目录或更改文件名。")
            }
            throw error
        }
        return target
    }
}

struct Track: Identifiable {
    let id = UUID()
    let source: URL
    var info: MediaInfo?
    var replacementCover: CoverReplacement?
    var coverFile: URL? { replacementCover?.url }
    var output: URL?
    var error: String?
    var selected = true
    var title: String { info?.tags["title"] ?? source.deletingPathExtension().lastPathComponent }
    var artist: String { info?.tags["artist"] ?? "艺人未知" }
    var canExport: Bool { info != nil && output == nil }
    var statuses: [TrackStatus] {
        if error != nil { return [info == nil ? .unreadable : .exportFailed] }
        guard let info else { return [.reading] }
        if output != nil {
            return info.coverPending == true ? [.exported, .coverPending] : [.exported]
        }
        return info.cover || coverFile != nil ? [.ready] : [.ready, .coverPending]
    }
}

enum TrackStatus: String, Identifiable {
    case reading = "正在读取"
    case coverPending = "待补封面"
    case ready = "可导出"
    case exported = "已导出"
    case unreadable = "读取失败"
    case exportFailed = "导出失败"

    var id: Self { self }

    var tint: Color {
        switch self {
        case .reading: .secondary
        case .coverPending: .orange
        case .ready, .exported: .green
        case .unreadable, .exportFailed: .red
        }
    }

    var symbol: String {
        switch self {
        case .reading: "hourglass"
        case .coverPending: "photo"
        case .ready: "arrow.down"
        case .exported: "checkmark"
        case .unreadable, .exportFailed: "exclamationmark"
        }
    }
}

struct TrackStatusLabels: View {
    let track: Track

    var body: some View {
        HStack(spacing: 4) {
            ForEach(track.statuses) { status in
                Label {
                    Text(status.rawValue).lineLimit(1)
                } icon: {
                    Image(systemName: status.symbol).foregroundStyle(status.tint)
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color(nsColor: .labelColor))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background {
                    Capsule().fill(Color(nsColor: .controlBackgroundColor))
                    Capsule().fill(status.tint.opacity(0.16))
                }
                .accessibilityLabel(status.rawValue)
            }
        }
    }
}

struct CoverReplacement {
    let url: URL
    let revision = UUID()
}

struct ArtworkRequest: Hashable {
    let url: URL
    let pixels: Int
    var revision: UUID? = nil

    var cacheKey: NSString { "\(url.absoluteString)|\(pixels)|\(revision?.uuidString ?? "")" as NSString }

    func read() async throws -> CGImage? {
        let data: Data
        if url.isFileURL {
            data = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
        } else {
            let (body, response) = try await URLSession.shared.data(from: url)
            try Backend.validate(response, body: body)
            data = body
        }
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }.value
    }
}

struct ImportScan {
    var files: [URL] = []
    var unsupported = 0
    var unreadable = 0

    static func scan(_ urls: [URL]) -> Self {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
        var result = Self()
        for url in urls {
            guard let type = try? url.resourceValues(forKeys: keys) else {
                result.unreadable += 1
                continue
            }
            if type.isDirectory == true {
                var errors = 0
                let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in errors += 1; return true }
                let music = entries?.compactMap { entry -> URL? in
                    guard let entry = entry as? URL, inputExtensions.contains(entry.pathExtension.lowercased()),
                          (try? entry.resourceValues(forKeys: keys))?.isRegularFile == true else { return nil }
                    return entry
                } ?? []
                result.files += music.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                result.unreadable += errors + (entries == nil ? 1 : 0)
            } else if type.isRegularFile == true && inputExtensions.contains(url.pathExtension.lowercased()) {
                result.files.append(url)
            } else {
                result.unsupported += 1
            }
        }
        return result
    }

    var warnings: String {
        var messages: [String] = []
        if unsupported > 0 { messages.append("\(unsupported) 项格式暂不支持") }
        if unreadable > 0 { messages.append("\(unreadable) 处无法读取，请检查访问权限") }
        return messages.isEmpty ? "" : messages.joined(separator: "；") + "。"
    }
}

@MainActor final class Library: ObservableObject {
    struct PlayingTrack {
        let id: Track.ID
        let title: String
        let artist: String
        let duration: Double?
    }

    private static let recentExportDirectoryKey = "recentExportDirectory"
    static let playbackRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    @Published var tracks: [Track] = []
    @Published var selection: Track.ID?
    @Published var target: URL?
    @Published var working = false
    @Published var queueTarget = false
    @Published var coverTarget = false
    @Published var message = ""
    @Published var backend: Backend? {
        didSet { scheduleOpenedFiles() }
    }
    @Published private(set) var exporting: Set<Track.ID> = []
    @Published private(set) var playing: PlayingTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var playbackRate: Float = 1

    var current: Track? { tracks.first { $0.id == selection } }
    var exportSelection: [Track] { tracks.filter { $0.selected && $0.canExport } }
    var queueSummary: String { "队列 \(tracks.count) 项 · 已选 \(exportSelection.count) 项" }
    var hasRemovableTracks: Bool { tracks.contains { !exporting.contains($0.id) } }

    let player = AVPlayer()
    private let defaults: UserDefaults
    private let artworkCache = NSCache<NSString, NSImage>()
    private var queueRevision = 0
    private var starting = false
    private var openedFiles: [URL] = []
    private var quitObserver: NSObjectProtocol?
    private var playbackObserver: NSKeyValueObservation?
    private var playbackErrorObserver: NSKeyValueObservation?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        artworkCache.totalCostLimit = 12 * 1024 * 1024
        artworkCache.countLimit = 200
        playbackObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshPlaybackState() }
        }
    }

    func start() async {
        guard backend == nil, !starting else { return }
        starting = true
        defer { starting = false }
        do {
            let started = try await Task.detached(priority: .userInitiated) { try Backend.start() }.value
            backend = started
            quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                          object: nil, queue: .main) { _ in
                if started.process.isRunning {
                    started.process.terminate()
                    started.process.waitUntilExit()
                }
            }
        } catch { message = error.localizedDescription }
    }

    var exportPickerStartDirectory: URL? {
        let recent = defaults.string(forKey: Self.recentExportDirectoryKey)
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let source = (current ?? tracks.first)?.source.deletingLastPathComponent()
        return [recent, source].compactMap { $0 }.first { directory in
            (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    func chooseExportDirectory(_ directory: URL) {
        target = directory
        defaults.set(directory.path, forKey: Self.recentExportDirectoryKey)
    }

    func select(_ id: Track.ID?) {
        // List reports nil when a click lands below the last row.
        guard let id, selection != id, tracks.contains(where: { $0.id == id }) else { return }
        selection = id
    }

    func setChecked(_ checked: Bool, for id: Track.ID) {
        guard let index = tracks.firstIndex(where: { $0.id == id }), tracks[index].canExport else { return }
        tracks[index].selected = checked
    }

    func selectAllForExport() {
        updateExportSelection { _ in true }
    }

    func invertExportSelection() {
        updateExportSelection { !$0 }
    }

    private func updateExportSelection(_ newValue: (Bool) -> Bool) {
        var updated = tracks
        for index in updated.indices where updated[index].canExport {
            updated[index].selected = newValue(updated[index].selected)
        }
        tracks = updated
    }

    func remove(_ id: Track.ID) {
        guard !exporting.contains(id), let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks.remove(at: index)
        if selection == id {
            selection = tracks.isEmpty ? nil : tracks[min(index, tracks.count - 1)].id
        }
    }

    func clearQueue() {
        queueRevision += 1
        openedFiles.removeAll()
        tracks.removeAll { !exporting.contains($0.id) }
        selection = tracks.first?.id
        message = tracks.isEmpty ? "" : "等待正在导出的 \(tracks.count) 项完成…"
        target = nil
        playbackErrorObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = nil
        refreshPlaybackState()
        setPlaybackRate(1)
    }

    func artworkRequest(for track: Track, pixels: Int) -> ArtworkRequest? {
        if let replacement = track.replacementCover {
            return ArtworkRequest(url: replacement.url, pixels: pixels, revision: replacement.revision)
        }
        guard let backend, let info = track.info, info.cover else { return nil }
        return ArtworkRequest(url: backend.endpoint("tracks/\(info.id)/cover"), pixels: pixels)
    }

    func artwork(for request: ArtworkRequest) async throws -> NSImage? {
        if let image = artworkCache.object(forKey: request.cacheKey) { return image }
        guard let bitmap = try await request.read() else { return nil }
        try Task.checkCancellation()
        let image = NSImage(cgImage: bitmap, size: .zero)
        artworkCache.setObject(image, forKey: request.cacheKey, cost: bitmap.bytesPerRow * bitmap.height)
        return image
    }

    func openExternalFile(_ url: URL) {
        guard url.isFileURL else { return }
        openedFiles.append(url)
        scheduleOpenedFiles()
    }

    private func scheduleOpenedFiles() {
        guard backend != nil, !working, !openedFiles.isEmpty else { return }
        Task {
            guard backend != nil, !working, !openedFiles.isEmpty else { return }
            let files = openedFiles
            openedFiles.removeAll()
            await add(files)
        }
    }

    func add(_ urls: [URL]) async {
        guard let backend, !working else { return }
        working = true
        let revision = queueRevision
        defer {
            working = false
            scheduleOpenedFiles()
        }
        message = "正在查找可导入的音乐…"
        let scan = await Task.detached(priority: .userInitiated) { ImportScan.scan(urls) }.value
        guard revision == queueRevision else { return }
        var known = Set(tracks.map { $0.source.resolvingSymlinksInPath() })
        let newTracks = scan.files.filter { known.insert($0.resolvingSymlinksInPath()).inserted }.map { Track(source: $0) }
        if newTracks.isEmpty {
            let status = scan.files.isEmpty ? "未找到可导入的网易云或 QQ 音乐文件。" : "这些文件已在队列中。"
            message = status + scan.warnings
            return
        }
        tracks.append(contentsOf: newTracks)
        if selection == nil { select(newTracks.first?.id) }
        message = "正在检查本次添加的 \(newTracks.count) 项…"
        for track in newTracks {
            guard revision == queueRevision else { return }
            guard tracks.contains(where: { $0.id == track.id }) else { continue }
            do {
                let endpoint = backend.endpoint("tracks", query: [.init(name: "name", value: track.source.lastPathComponent)])
                let info = try await backend.submit(endpoint, file: track.source)
                guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { continue }
                tracks[index].info = info
            } catch {
                guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { continue }
                tracks[index].error = error.localizedDescription
                tracks[index].selected = false
            }
        }
        if revision == queueRevision { message = scan.warnings }
    }

    func play(_ id: Track.ID) {
        guard let backend, let track = tracks.first(where: { $0.id == id }), let info = track.info else { return }
        if playing?.id != id {
            let item = AVPlayerItem(url: backend.endpoint("tracks/\(info.id)/audio"))
            playbackErrorObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.player.currentItem === item, item.status == .failed else { return }
                    self.message = item.error?.localizedDescription ?? "试听失败，请重试。"
                    self.player.replaceCurrentItem(with: nil)
                    self.playing = nil
                    self.refreshPlaybackState()
                }
            }
            playing = PlayingTrack(id: id, title: track.title, artist: track.artist, duration: info.duration)
            player.replaceCurrentItem(with: item)
        }
        resumePlayback()
    }

    func playRow(_ id: Track.ID) {
        if playing?.id == id && isPlaying {
            pausePlayback()
        } else {
            play(id)
        }
    }

    func togglePlayback() {
        if isPlaying {
            pausePlayback()
        } else if playing != nil {
            resumePlayback()
        } else if let selection {
            play(selection)
        }
    }

    func setPlaybackRate(_ rate: Float) {
        guard Self.playbackRates.contains(rate) else { return }
        playbackRate = rate
        player.defaultRate = rate
        if isPlaying { player.rate = rate }
    }

    private func resumePlayback() {
        if let duration = player.currentItem?.duration.seconds,
           duration.isFinite, duration > 0, player.currentTime().seconds >= duration - 0.05 {
            player.seek(to: .zero)
        }
        player.play()
        refreshPlaybackState()
    }

    private func pausePlayback() {
        player.pause()
        refreshPlaybackState()
    }

    private func refreshPlaybackState() {
        let active = player.timeControlStatus != .paused
        if isPlaying != active { isPlaying = active }
    }

    func setCover(_ file: URL, for id: Track.ID) async {
        guard !exporting.contains(id), tracks.first(where: { $0.id == id })?.info?.coverEditable == true else { return }
        do {
            let cover = CoverReplacement(url: file)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let request = ArtworkRequest(url: file, pixels: 480, revision: cover.revision)
            guard ["jpg", "jpeg", "png"].contains(file.pathExtension.lowercased()), size > 0, size <= 16 * 1024 * 1024,
                  try await artwork(for: request) != nil else {
                throw NoticeError(message: "封面需为不超过 16 MB 的 JPEG 或 PNG。")
            }
            guard !exporting.contains(id), let index = tracks.firstIndex(where: { $0.id == id }) else { return }
            tracks[index].replacementCover = cover
            message = "封面已预览，导出时写入。"
        } catch {
            if tracks.contains(where: { $0.id == id }) { message = error.localizedDescription }
        }
    }

    func resetCover(for id: Track.ID) {
        guard !exporting.contains(id), let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[index].replacementCover = nil
    }

    func exportSelected() async {
        guard let backend, !working else { return }
        let batch = exportSelection
        let outputDirectory = target
        let revision = queueRevision
        let batchIDs = Set(batch.map(\.id))
        working = true
        exporting = batchIDs
        defer {
            if revision != queueRevision {
                tracks.removeAll { batchIDs.contains($0.id) }
                selection = tracks.first?.id
            }
            working = false
            exporting.removeAll()
            scheduleOpenedFiles()
        }
        var count = 0
        for track in batch {
            defer { exporting.remove(track.id) }
            guard let info = track.info else { continue }
            do {
                let endpoint = backend.endpoint("tracks/\(info.id)/export", query: [
                    .init(name: "name", value: track.source.deletingPathExtension().lastPathComponent),
                    .init(name: "cover", value: track.coverFile == nil ? "0" : "1")
                ])
                let result = try await backend.submit(endpoint, file: track.coverFile)
                let directory = outputDirectory ?? track.source.deletingLastPathComponent()
                let output = try await backend.download("tracks/\(info.id)/export", to: directory,
                    name: result.outputName ?? "\(track.title).\(info.format)")
                guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { continue }
                tracks[index].output = output
                tracks[index].info = result
                tracks[index].error = nil
                count += 1
            } catch {
                if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                    tracks[index].error = error.localizedDescription
                }
            }
        }
        message = revision == queueRevision ? "已导出 \(count) / \(batch.count) 项。" : ""
    }

    func archive(_ track: Track) async {
        guard let backend, let info = track.info, let output = track.output else { return }
        do {
            let saved = try await backend.download("tracks/\(info.id)/archive", to: output.deletingLastPathComponent(),
                                                   name: output.lastPathComponent + ".zip")
            NSWorkspace.shared.activateFileViewerSelecting([saved])
        } catch { message = error.localizedDescription }
    }
}

func timeLabel(_ seconds: Double?, milliseconds: Bool = false) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max / 1000) else { return "—" }
    if milliseconds {
        let total = Int((seconds * 1000).rounded())
        return String(format: "%lld:%02lld.%03lld", total / 60_000, total / 1_000 % 60, total % 1000)
    }
    let whole = Int(seconds)
    return String(format: "%lld:%02lld", whole / 60, whole % 60)
}

struct TimelineHover: Equatable {
    let x: CGFloat
    let seconds: Double

    init?(x: CGFloat, rail: CGRect, duration: Double) {
        guard rail.width > 0, duration.isFinite, duration > 0 else { return nil }
        self.x = min(rail.maxX, max(rail.minX, x))
        seconds = Double((self.x - rail.minX) / rail.width) * duration
    }
}

final class TrackingSlider: NSSlider {
    var onHover: ((TimelineHover?) -> Void)?
    var onDrag: ((Double) -> Void)?
    var onSeek: ((Double) -> Void)?
    private var hoverTracking: NSTrackingArea?
    private(set) var isScrubbing = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    private func previewPosition(_ event: NSEvent) {
        guard isEnabled, let sliderCell = cell as? NSSliderCell else { return }
        let position = convert(event.locationInWindow, from: nil)
        let rail = sliderCell.barRect(flipped: isFlipped)
        onHover?(TimelineHover(x: position.x, rail: rail, duration: maxValue))
    }

    override func mouseEntered(with event: NSEvent) { previewPosition(event) }
    override func mouseMoved(with event: NSEvent) { previewPosition(event) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isScrubbing = true
        super.mouseDown(with: event)
        isScrubbing = false
        onSeek?(doubleValue)
    }

    @objc func updateValue() {
        if isScrubbing {
            onDrag?(doubleValue)
        } else {
            onSeek?(doubleValue)
        }
    }
}

struct TimelineSlider: NSViewRepresentable {
    let elapsed: Double
    let duration: Double
    let onHover: (TimelineHover?) -> Void
    let onDrag: (Double) -> Void
    let onSeek: (Double) -> Void

    func makeNSView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider()
        slider.controlSize = .small
        slider.isContinuous = true
        slider.minValue = 0
        slider.target = slider
        slider.action = #selector(TrackingSlider.updateValue)
        slider.setAccessibilityLabel("试听进度")
        return slider
    }

    func updateNSView(_ slider: TrackingSlider, context: Context) {
        slider.onHover = onHover
        slider.onDrag = onDrag
        slider.onSeek = onSeek
        slider.isEnabled = duration > 0
        slider.maxValue = duration > 0 ? duration : 1
        if !slider.isScrubbing { slider.doubleValue = min(slider.maxValue, max(0, elapsed)) }
    }
}

func rateLabel(_ rate: Float) -> String { "\(String(format: "%g", rate))×" }

struct ArtworkView<Placeholder: View>: View {
    let library: Library
    let request: ArtworkRequest?
    var square = false
    @ViewBuilder let placeholder: () -> Placeholder
    private var loaded = SwiftUI.State<(request: ArtworkRequest, image: NSImage)?>(wrappedValue: nil)

    var body: some View {
        ZStack {
            if let loaded = loaded.wrappedValue, loaded.request == request {
                let image = Image(nsImage: loaded.image).resizable()
                if square { image.scaledToFill() } else { image.scaledToFit() }
            } else {
                placeholder()
            }
        }
        .clipped()
        .task(id: request) {
            loaded.wrappedValue = nil
            guard let request, let image = try? await library.artwork(for: request), !Task.isCancelled else { return }
            loaded.wrappedValue = (request, image)
        }
    }
}

struct AudioControls: View {
    @ObservedObject var library: Library
    private var scrubPosition = SwiftUI.State<Double?>(wrappedValue: nil)
    private var hover = SwiftUI.State<TimelineHover?>(wrappedValue: nil)

    var body: some View {
        HStack(spacing: 12) {
            Button {
                library.togglePlayback()
            } label: {
                Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 24)
            }
            .disabled(library.playing == nil && library.current?.info == nil)
            .accessibilityLabel(library.isPlaying ? "暂停试听" : "播放试听")
            .help(library.isPlaying ? "暂停试听" : "播放试听")

            VStack(alignment: .leading, spacing: 2) {
                Text(library.playing?.title ?? "选择曲目试听")
                    .font(.callout.weight(library.playing == nil ? .regular : .semibold))
                    .foregroundStyle(library.playing == nil ? .secondary : .primary)
                    .lineLimit(1)
                if let playing = library.playing {
                    Text(playing.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 128, height: 32, alignment: .leading)
            .help(library.playing.map { "\($0.title) · \($0.artist)" } ?? "选择一首曲目试听")
            .accessibilityIdentifier("playing-track-title")

            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let assetDuration = library.player.currentItem?.duration.seconds
                let availableDuration = assetDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let duration = availableDuration ?? library.playing?.duration
                let now = library.player.currentTime().seconds
                progress(availableDuration ?? 0, now: now, duration: duration)
            }
            rateControl
        }
        .padding(.horizontal, 15)
        .frame(height: 48)
        .onChange(of: library.playing?.id) { _, _ in
            scrubPosition.wrappedValue = nil
            hover.wrappedValue = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("全局试听播放条")
    }

    private func progress(_ seekableDuration: Double, now: Double, duration: Double?) -> some View {
        let elapsed = scrubPosition.wrappedValue ?? (now.isFinite && now >= 0 ? now : 0)
        return HStack(spacing: 8) {
            Text(timeLabel(elapsed)).frame(width: 34, alignment: .trailing)
            TimelineSlider(elapsed: elapsed, duration: seekableDuration, onHover: { value in
                hover.wrappedValue = value
            }, onDrag: { seconds in
                scrubPosition.wrappedValue = seconds
            }, onSeek: { seconds in
                library.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000))
                scrubPosition.wrappedValue = nil
            })
            .frame(minWidth: 160, maxWidth: .infinity)
            .frame(height: 20)
            .overlay(alignment: .topLeading) {
                if let hover = hover.wrappedValue {
                    GeometryReader { geometry in
                        Text(timeLabel(hover.seconds, milliseconds: true))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                            .fixedSize()
                            .position(x: min(geometry.size.width - 39, max(39, hover.x)), y: -10)
                            .accessibilityHidden(true)
                    }
                    .allowsHitTesting(false)
                }
            }
            Text(timeLabel(duration)).frame(width: 36, alignment: .leading)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private var rateControl: some View {
        Menu {
            ForEach(Library.playbackRates, id: \.self) { rate in
                Button {
                    library.setPlaybackRate(rate)
                } label: {
                    if rate == library.playbackRate {
                        Label(rateLabel(rate), systemImage: "checkmark")
                    } else {
                        Text(rateLabel(rate))
                    }
                }
            }
        } label: {
            Text(rateLabel(library.playbackRate)).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("播放速度")
        .accessibilityLabel("播放速度")
        .accessibilityValue(rateLabel(library.playbackRate))
    }
}

func droppedURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) -> Bool {
    let providers = providers.filter { $0.canLoadObject(ofClass: NSURL.self) }
    guard !providers.isEmpty else { return false }
    Task { @MainActor in
        var files: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    continuation.resume(returning: object as? URL)
                }
            }
            if let url, url.isFileURL { files.append(url) }
        }
        completion(files)
    }
    return true
}

struct DropInvitation: View {
    let icon: String
    let title: String
    let dropTitle: String
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(isTargeted ? dropTitle : title)
                .font(.title3.weight(.semibold))
            Text("或点击选择")
                .foregroundStyle(Color.accentColor)
                .font(.callout)
                .opacity(isTargeted ? 0 : 1)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 16)
                .fill(isTargeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.025))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.45),
                              style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        }
        .contentShape(Rectangle())
    }
}

private func bundledImage(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    return NSImage(contentsOf: url)
}

struct AuthorAvatar: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let avatar = bundledImage("author-avatar") {
                Image(nsImage: avatar).renderingMode(.original).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

@MainActor
final class WorkbenchSplitController: NSSplitViewController {
    static let queueMinimum: CGFloat = 330
    static let detailsMinimum: CGFloat = 270
    private var positioned = false

    static func initialQueueWidth(for availableWidth: CGFloat) -> CGFloat {
        min(max(availableWidth * 2 / 3, queueMinimum), availableWidth - detailsMinimum)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = splitView.bounds.width - splitView.dividerThickness
        guard !positioned, width >= Self.queueMinimum + Self.detailsMinimum else { return }
        positioned = true
        splitView.setPosition(Self.initialQueueWidth(for: width), ofDividerAt: 0)
    }

    func appendPane<Content: View>(_ content: Content, minimumWidth: CGFloat) {
        let item = NSSplitViewItem(viewController: NSHostingController(rootView: content))
        item.minimumThickness = minimumWidth
        addSplitViewItem(item)
    }
}

struct WorkbenchSplit<Queue: View, Details: View>: NSViewControllerRepresentable {
    let queue: Queue
    let details: Details

    func makeNSViewController(context: Context) -> WorkbenchSplitController {
        let controller = WorkbenchSplitController()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin
        controller.appendPane(queue, minimumWidth: WorkbenchSplitController.queueMinimum)
        controller.appendPane(details, minimumWidth: WorkbenchSplitController.detailsMinimum)
        return controller
    }

    func updateNSViewController(_ controller: WorkbenchSplitController, context: Context) {
        (controller.splitViewItems[0].viewController as? NSHostingController<Queue>)?.rootView = queue
        (controller.splitViewItems[1].viewController as? NSHostingController<Details>)?.rootView = details
    }
}

struct Workbench: View {
    @ObservedObject var library: Library

    private var aboutOpen = SwiftUI.State<Bool>(wrappedValue: false)

    var body: some View {
        VStack(spacing: 0) {
            if library.tracks.isEmpty {
                emptyQueue
            } else {
                WorkbenchSplit(queue: queue, details: detailPane)
            }
            Divider()
            AudioControls(library: library)
            Divider()
            HStack {
                Button(library.target?.lastPathComponent ?? "与源文件同目录", action: chooseExportDirectory)
                if library.target != nil { Button("恢复同目录") { library.target = nil } }
                Spacer()
                if !library.message.isEmpty {
                    Text(library.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(library.queueSummary).font(.caption).monospacedDigit()
                if library.working { ProgressView().controlSize(.small) }
                Button("导出所选") { Task { await library.exportSelected() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(library.working || library.exportSelection.isEmpty)
            }.padding(15)
        }
        .frame(minWidth: 750, minHeight: 540)
        .toolbar {
            ToolbarItem {
                Button {
                    aboutOpen.wrappedValue.toggle()
                } label: {
                    AuthorAvatar(size: 24)
                }
                .accessibilityLabel("关于" + productName)
                .help("作者、联系方式与 GitHub")
                .popover(isPresented: aboutOpen.projectedValue, arrowEdge: .bottom) { ProjectAbout() }
            }
        }
        .task { await library.start() }
    }

    @ViewBuilder private var detailPane: some View {
        if let track = library.current { detail(track) }
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = library.exportPickerStartDirectory
        if panel.runModal() == .OK, let directory = panel.url {
            library.chooseExportDirectory(directory)
        }
    }

    private func chooseInputs() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "导入"
        panel.message = "选择音乐文件或文件夹。选择文件夹会查找其中及子文件夹内的网易云和 QQ 音乐。"
        if panel.runModal() == .OK { Task { await library.add(panel.urls) } }
    }

    private func acceptInputs(_ providers: [NSItemProvider]) -> Bool {
        droppedURLs(providers) { urls in Task { await library.add(urls) } }
    }

    private var emptyQueue: some View {
        Button(action: chooseInputs) {
            DropInvitation(icon: "tray.and.arrow.down", title: "将音乐文件或文件夹拖到这里",
                           dropTitle: "松开即可导入", isTargeted: library.queueTarget)
                .frame(width: 375, height: 160)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加音乐文件或文件夹")
        .accessibilityHint("也可将文件或文件夹拖到这里")
        .disabled(library.backend == nil || library.working)
        .keyboardShortcut("o")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $library.queueTarget, perform: acceptInputs)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出队列").font(.largeTitle.bold())
            HStack(spacing: 8) {
                Button("添加", systemImage: "plus") { chooseInputs() }
                    .help("添加文件或文件夹")
                    .accessibilityLabel("添加文件或文件夹")
                    .disabled(library.backend == nil || library.working)
                    .keyboardShortcut("o")
                Spacer()
                Button("全选") { library.selectAllForExport() }
                    .disabled(!library.tracks.contains(where: { $0.canExport && !$0.selected }))
                    .help("勾选全部可导出的曲目")
                Button("反选") { library.invertExportSelection() }
                    .disabled(!library.tracks.contains(where: \.canExport))
                    .help("反转可导出曲目的勾选")
                Menu {
                    Button("清空队列") { library.clearQueue() }
                        .disabled(!library.hasRemovableTracks)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(library.tracks.isEmpty)
                .help("队列操作")
                .accessibilityLabel("队列操作")
            }
            List(selection: Binding(get: { library.selection }, set: { library.select($0) })) {
                ForEach(library.tracks) { track in
                    queueRow(track).tag(track.id)
                }
            }
        }
        .padding(20)
        .background(library.queueTarget ? Color.accentColor.opacity(0.10) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $library.queueTarget, perform: acceptInputs)
    }

    private func queueRow(_ track: Track) -> some View {
        let audible = library.playing?.id == track.id && library.isPlaying
        return HStack(spacing: 8) {
            Toggle("勾选 \(track.title) 用于导出", isOn: Binding(
                get: { track.selected },
                set: { library.setChecked($0, for: track.id) }
            ))
            .toggleStyle(.checkbox).labelsHidden().disabled(!track.canExport)
            HStack(spacing: 9) {
                ArtworkView(library: library, request: library.artworkRequest(for: track, pixels: 88), square: true) {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary).overlay {
                        Image(systemName: "music.note").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).fontWeight(.medium).lineLimit(1)
                    if track.info != nil {
                        Text(track.artist).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }
                    TrackStatusLabels(track: track)
                        .help(track.error ?? "")

                }
                Spacer(minLength: 0)
                Text(timeLabel(track.info?.duration))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("时长 \(timeLabel(track.info?.duration))")
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                library.select(track.id)
                library.play(track.id)
            })
            .help(track.source.lastPathComponent)

            Button {
                library.playRow(track.id)
            } label: {
                Image(systemName: audible ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(track.info == nil)
            .help(audible ? "暂停试听" : "试听此曲")
            .accessibilityLabel((audible ? "暂停 " : "试听 ") + track.title + " · " + track.artist)
        }
        .padding(.vertical, 2)
        .accessibilityAction(named: Text(audible ? "暂停试听" : "试听此曲")) {
            if track.info != nil { library.playRow(track.id) }
        }
        .contextMenu {
            Button("移出队列") { library.remove(track.id) }
                .disabled(library.exporting.contains(track.id))
        }
    }

    private func chooseCover(for id: Track.ID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png]
        panel.prompt = "选择封面"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await library.setCover(url, for: id) }
        }
    }

    @ViewBuilder private func coverArea(_ track: Track, request: ArtworkRequest?) -> some View {
        if track.info?.coverEditable == true {
            editableCoverArea(track, request: request)
        } else if request != nil {
            ArtworkView(library: library, request: request) { Image(systemName: "photo") }
                .frame(maxWidth: .infinity).frame(height: 205)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("内嵌封面")
        }
    }

    private func editableCoverArea(_ track: Track, request: ArtworkRequest?) -> some View {
        let invitation = DropInvitation(icon: "photo", title: "将封面图片拖到这里",
                                        dropTitle: request == nil ? "松开即可添加封面" : "松开即可更换封面",
                                        isTargeted: library.coverTarget)
        return Button {
            chooseCover(for: track.id)
        } label: {
            ArtworkView(library: library, request: request) { invitation }
                .frame(maxWidth: .infinity).frame(height: 205)
                .background(Color.accentColor.opacity(request == nil ? 0 : 0.08))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay {
                    if library.coverTarget && request != nil {
                        invitation.accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(library.exporting.contains(track.id))
        .accessibilityLabel(request == nil ? "选择封面图片" : "更换封面图片")
        .accessibilityHint("也可拖入 JPEG 或 PNG")
        .onDrop(of: [.fileURL], isTargeted: $library.coverTarget) { providers in
            guard !library.exporting.contains(track.id) else { return false }
            return droppedURLs(providers) { urls in
                if let image = urls.first { Task { await library.setCover(image, for: track.id) } }
            }
        }
    }

    func detail(_ track: Track) -> some View {
        let cover = library.artworkRequest(for: track, pixels: 480)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                coverArea(track, request: cover)
                if track.coverFile != nil {
                    Button("撤销换图") { library.resetCover(for: track.id) }
                        .disabled(library.exporting.contains(track.id))
                }
                Text(track.title).font(.title2.bold()).textSelection(.enabled)
                TrackStatusLabels(track: track)
                if let error = track.error {
                    Text(error).foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                }
                if let info = track.info {
                    Text(track.artist + " · " + (info.tags["album"] ?? "专辑未知")).foregroundStyle(.secondary)
                    Text("\(info.format.uppercased()) · \(info.sampleRate ?? "—") Hz · \(info.channels) 声道").font(.caption)
                    if !info.coverEditable {
                        Text("保留已有封面。此格式暂不支持更换封面。").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(track.source.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("试听此曲", systemImage: "play.fill") { library.play(track.id) }
                    if let output = track.output {
                        HStack {
                            Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                            Button("另存原件归档") { Task { await library.archive(track) } }
                        }
                    }
                }
            }.padding(20)
        }
    }
}

struct ProjectAbout: View {
    private let contact = "g.io8oi@gmail.com"
    private let repository = URL(string: "https://github.com/HouJia/ncmdump")!

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(productName).font(.title3.bold())
                Spacer()
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(version).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text("音乐格式转换与批量导出").font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack(spacing: 9) {
                AuthorAvatar(size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Jace").font(.callout.weight(.semibold))
                    Link(contact, destination: URL(string: "mailto:" + contact)!)
                        .font(.caption).help("通过邮件联系")
                }
                Spacer(minLength: 16)
                Link(destination: repository) {
                    HStack(spacing: 6) {
                        if let mark = bundledImage("github-mark") {
                            Image(nsImage: mark).renderingMode(.template).resizable().scaledToFit()
                                .frame(width: 14, height: 14).accessibilityHidden(true)
                        }
                        Text("GitHub").font(.callout)
                    }
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                .help("在 GitHub 查看项目源码")
                .accessibilityLabel("GitHub 项目源码")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("作者与联系")
        }
        .padding(18)
        .frame(width: 330)
    }
}

@MainActor
final class WorkbenchApplicationDelegate: NSObject, NSApplicationDelegate {
    let library = Library()

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { library.openExternalFile(url) }
    }
}

struct DesktopApp: App {
    @NSApplicationDelegateAdaptor(WorkbenchApplicationDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(productName) { Workbench(library: appDelegate.library) }
            .defaultSize(width: 880, height: 650)
    }
}

@MainActor func runSmoke(_ files: [String]) async throws {
    let backend = try Backend.start()
    defer { backend.process.terminate(); backend.process.waitUntilExit() }
    let folder = URL(fileURLWithPath: files[0], isDirectory: true)
    let rail = CGRect(x: 10, y: 0, width: 200, height: 4)
    guard let hover = TimelineHover(x: 70, rail: rail, duration: 226.24),
          timeLabel(hover.seconds, milliseconds: true) == "1:07.872",
          TimelineHover(x: -2, rail: rail, duration: 226.24)?.seconds == 0,
          TimelineHover(x: 250, rail: rail, duration: 226.24)?.seconds == 226.24,
          TimelineHover(x: 70, rail: rail, duration: 0) == nil else {
        throw NoticeError(message: "悬停时间的毫秒映射或边界不正确。")
    }
    let testTree = folder.appendingPathComponent("导入目录测试", isDirectory: true)
    let child = testTree.appendingPathComponent("子目录", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: testTree) }
    let sampleType = URL(fileURLWithPath: files[1]).pathExtension.uppercased()
    let nested = child.appendingPathComponent("递归测试." + sampleType)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: files[1]), to: nested)
    try Data("歌词".utf8).write(to: child.appendingPathComponent("递归测试.lrc"))
    try Data().write(to: testTree.appendingPathComponent(".忽略.ncm"))
    let folderLibrary = Library()
    folderLibrary.backend = backend
    await folderLibrary.add([testTree, nested])
    guard folderLibrary.tracks.count == 1, folderLibrary.tracks.first?.info != nil else {
        throw NoticeError(message: "未正确导入子目录中的曲目或去除重复文件。")
    }
    print("文件夹递归导入、忽略歌词和隐藏文件、去重及毫秒映射：通过")
    let pending = Library()
    pending.openExternalFile(nested)
    pending.openExternalFile(nested)
    guard pending.tracks.isEmpty else { throw NoticeError(message: "准备服务前误启动了系统文件导入。") }
    pending.backend = backend
    for _ in 0..<200 {
        if pending.tracks.count == 1, pending.tracks[0].info != nil, !pending.working { break }
        try await Task.sleep(nanoseconds: 25_000_000)
    }
    guard pending.tracks.count == 1, pending.tracks[0].info != nil,
          pending.selection == pending.tracks[0].id, pending.playing == nil else {
        throw NoticeError(message: "系统打开的文件没有正确去重、导入或保留待试听状态。")
    }
    print("系统打开：引擎就绪后导入、去重并显示详情，通过")

    let suite = "com.hjs.media-workbench.smoke.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Library(defaults: defaults)
    preferences.tracks = [Track(source: URL(fileURLWithPath: files[1])), Track(source: nested)]
    preferences.select(preferences.tracks[1].id)
    guard preferences.exportPickerStartDirectory == child else {
        throw NoticeError(message: "首次选择目录时没有定位到当前曲目的源目录。")
    }
    preferences.chooseExportDirectory(testTree)
    preferences.clearQueue()
    let reopened = Library(defaults: defaults)
    reopened.tracks = [Track(source: nested)]
    guard reopened.target == nil, reopened.exportPickerStartDirectory == testTree else {
        throw NoticeError(message: "上次所选目录没有跨会话保留，或错误地改变了导出模式。")
    }
    let removable = testTree.appendingPathComponent("removed", isDirectory: true)
    try FileManager.default.createDirectory(at: removable, withIntermediateDirectories: false)
    reopened.chooseExportDirectory(removable)
    try FileManager.default.removeItem(at: removable)
    guard reopened.exportPickerStartDirectory == child,
          WorkbenchSplitController.initialQueueWidth(for: 879) == 586,
          WorkbenchSplitController.initialQueueWidth(for: 749) == 479 else {
        throw NoticeError(message: "失效目录回退或分栏初始宽度不正确。")
    }
    print("目录选择起点、跨会话保留、失效回退及分栏尺寸：通过")

    var inspected: [Track] = []
    for name in files.dropFirst() {
        let input = URL(fileURLWithPath: name)
        let decoded = try await backend.submit(backend.endpoint("tracks", query: [.init(name: "name", value: input.lastPathComponent)]), file: input)
        inspected.append(Track(source: input, info: decoded))
        let media = backend.endpoint("tracks/\(decoded.id)/audio")
        var seek = URLRequest(url: media); seek.setValue("bytes=0-127", forHTTPHeaderField: "Range")
        let (range, response) = try await URLSession.shared.data(for: seek)
        guard (response as? HTTPURLResponse)?.statusCode == 206, range.count == 128 else {
            throw NoticeError(message: "试听读取验证失败。")
        }
        let output = try await backend.submit(backend.endpoint("tracks/\(decoded.id)/export"))
        _ = try await backend.download("tracks/\(decoded.id)/export", to: folder,
                                       name: output.outputName ?? "export.\(decoded.format)")
        print("\(decoded.format) \(decoded.tags["title"] ?? "—") \(decoded.tags["artist"] ?? "—") \(decoded.tags["album"] ?? "—") cover=\(decoded.cover)")
    }
    if inspected.count >= 2 {
        let library = Library()
        library.backend = backend
        library.tracks = inspected
        let first = inspected[0]
        let second = inspected[1]
        if let missing = inspected.first(where: { $0.info?.cover == false }),
           missing.statuses != [.ready, .coverPending] {
            throw NoticeError(message: "待补封面的曲目没有先显示可导出标签。")
        }
        if first.info?.coverEditable == true,
           let fixture = Bundle.main.url(forResource: "author-avatar", withExtension: "png") {
            let original = library.artworkRequest(for: first, pixels: 480)
            await library.setCover(fixture, for: first.id)
            guard let changed = library.tracks.first, let request = library.artworkRequest(for: changed, pixels: 480),
                  request.url == fixture, request.revision != nil, changed.statuses.contains(.ready),
                  !changed.statuses.contains(.coverPending) else {
                throw NoticeError(message: "设置封面没有更新预览状态。")
            }
            library.resetCover(for: first.id)
            guard let reverted = library.tracks.first, library.artworkRequest(for: reverted, pixels: 480) == original else {
                throw NoticeError(message: "撤销没有恢复源封面状态。")
            }
            print("选择封面、更新状态、撤销恢复：通过")
        }
        library.select(first.id)
        library.togglePlayback()
        guard let playingItem = library.player.currentItem else {
            throw NoticeError(message: "全局试听未准备。")
        }
        library.select(nil)
        library.select(first.id)
        library.select(second.id)
        guard library.selection == second.id, library.playing?.id == first.id,
              library.player.currentItem === playingItem else {
            throw NoticeError(message: "浏览队列时重置了试听。")
        }
        library.playRow(second.id)
        guard let secondItem = library.player.currentItem, secondItem !== playingItem,
              library.playing?.id == second.id else {
            throw NoticeError(message: "行内试听未切换。")
        }
        library.setPlaybackRate(1.5)
        guard library.player.defaultRate == 1.5, library.playbackRate == 1.5 else {
            throw NoticeError(message: "倍速没有同步给播放器。")
        }
        library.togglePlayback()
        guard !library.isPlaying else { throw NoticeError(message: "暂停未生效。") }
        library.setPlaybackRate(0.75)
        guard !library.isPlaying, library.player.rate == 0 else {
            throw NoticeError(message: "暂停时改变倍速触发了播放。")
        }
        library.togglePlayback()
        library.remove(second.id)
        guard library.playing?.id == second.id, library.player.currentItem === secondItem else {
            throw NoticeError(message: "单项移除打断了试听。")
        }
        library.message = "上次导入提示"
        library.clearQueue()
        guard library.tracks.isEmpty, library.selection == nil, library.playing == nil,
              library.player.currentItem == nil, !library.isPlaying, library.playbackRate == 1,
              library.message.isEmpty,
              inspected.allSatisfy({ FileManager.default.fileExists(atPath: $0.source.path) }) else {
            throw NoticeError(message: "清空队列没有恢复到初始状态。")
        }
        print("浏览不打断、行内切歌、倍速、单项移除和清空停止试听：通过")

        let exportFolder = folder.appendingPathComponent("清空时的导出", isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        library.tracks = [first, second]
        library.target = exportFolder
        let exportTask = Task { await library.exportSelected() }
        for _ in 0..<50 {
            if library.working { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard library.working else { throw NoticeError(message: "未能覆盖正在导出时清空的场景。") }
        library.clearQueue()
        await exportTask.value
        let artifacts = try FileManager.default.contentsOfDirectory(at: exportFolder, includingPropertiesForKeys: nil)
        guard artifacts.count == 2, library.tracks.isEmpty, library.selection == nil, library.message.isEmpty else {
            throw NoticeError(message: "清空队列影响了正在写出的文件或未恢复界面。")
        }
        print("导出中清空：保留两份成品，批次结束后恢复空队列")
    }
    if inspected.count >= 3 {
        let library = Library()
        library.backend = backend
        await library.add(inspected.prefix(2).map(\.source))
        await library.add([inspected[2].source])
        guard library.queueSummary == "队列 3 项 · 已选 3 项",
              library.exportSelection.count == 3, library.message.isEmpty else {
            throw NoticeError(message: "分批导入的队列与可导出计数不一致。")
        }
        library.setChecked(false, for: library.tracks[0].id)
        guard library.queueSummary == "队列 3 项 · 已选 2 项" else {
            throw NoticeError(message: "取消勾选后没有更新选中数。")
        }
        library.invertExportSelection()
        guard library.exportSelection.map(\.id) == [library.tracks[0].id] else {
            throw NoticeError(message: "反选后没有只选中原先未勾选的曲目。")
        }
        library.selectAllForExport()
        guard library.exportSelection.count == 3, library.tracks.allSatisfy({ ($0.info?.duration ?? 0) > 0 }) else {
            throw NoticeError(message: "全选或时长不正确。")
        }
        if let covered = library.tracks.first(where: { $0.info?.cover == true }),
           let request = library.artworkRequest(for: covered, pixels: 88) {
            guard let image = try await library.artwork(for: request), image.size.width <= 88, image.size.height <= 88 else {
                throw NoticeError(message: "封面缩略图无效。")
            }
        }
        print("分批加入 2+1、全选、反选、时长和封面缩略图：通过")
    }
}

if CommandLine.arguments.dropFirst().first == "--smoke", CommandLine.arguments.count >= 4 {
    let files = Array(CommandLine.arguments.dropFirst(2))
    Task.detached {
        do { try await runSmoke(files); exit(0) }
        catch { print(error.localizedDescription); exit(1) }
    }
    dispatchMain()
} else {
    DesktopApp.main()
}
