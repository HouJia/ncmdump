import AppKit
import AVKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct MediaInfo: Decodable {
    let id: String
    let format: String
    let tags: [String: String]
    let cover: Bool
    let sampleRate: String?
    let channels: Int
    let outputName: String?
    let coverPending: Bool?

    enum CodingKeys: String, CodingKey {
        case id, format, tags, cover, channels
        case sampleRate = "sample_rate", outputName = "output_name", coverPending = "cover_pending"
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
        let server = resources.appendingPathComponent("server.py")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = python
        process.arguments = [server.path, "--engine", bundledCLI.path, "--port", "0"]
        process.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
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
    var coverFile: URL?
    var coverImage: NSImage?
    var output: URL?
    var error: String?
    var selected = true
    var title: String { info?.tags["title"] ?? source.deletingPathExtension().lastPathComponent }
    var artist: String { info?.tags["artist"] ?? "艺人未知" }
    var status: String {
        if let error { return error }
        if output != nil { return info?.coverPending == true ? "已导出 · 待补封面" : "已导出" }
        if info == nil { return "正在读取" }
        return info?.cover == true || coverFile != nil ? "可导出" : "待补封面 · 可导出"
    }
}

@MainActor final class Library: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var selection: Track.ID?
    @Published var target: URL?
    @Published var working = false
    @Published var queueTarget = false
    @Published var coverTarget = false
    @Published var message = ""
    @Published var backend: Backend?
    @Published var coverCache: [Track.ID: NSImage] = [:]
    var exportSelection: [Track] { tracks.filter { $0.selected && $0.info != nil && $0.output == nil } }
    var queueSummary: String { "队列 \(tracks.count) 项 · 已选 \(exportSelection.count) 项" }
    let player = AVPlayer()
    @Published private(set) var playing: Track.ID?
    private var quitObserver: NSObjectProtocol?

    func start() async {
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

    func select(_ id: Track.ID?) {
        // List may emit nil when a click lands outside a row. Keep the current track.
        guard let id, selection != id, tracks.contains(where: { $0.id == id }) else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = nil
        selection = id
    }

    func add(_ urls: [URL]) async {
        guard let backend, !working else { return }
        let input = urls.filter { $0.pathExtension.lowercased() == "ncm" }
        let rejected = urls.count - input.count
        if input.isEmpty { message = "当前仅支持 NCM。其他格式等待对应插件。"; return }
        let newTracks = input.filter { url in !tracks.contains { $0.source == url } }.map { Track(source: $0) }
        if newTracks.isEmpty {
            message = rejected > 0 ? "本次无新增曲目，\(rejected) 项格式暂不支持。" : "这些文件已在队列中。"
            return
        }
        tracks.append(contentsOf: newTracks)
        if selection == nil { select(newTracks.first?.id) }
        message = "正在检查本次添加的 \(newTracks.count) 项…"
        working = true
        defer { working = false }
        for track in newTracks {
            guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { continue }
            do {
                let endpoint = backend.endpoint("tracks", query: [.init(name: "name", value: track.source.lastPathComponent)])
                let info = try await backend.submit(endpoint, file: track.source)
                tracks[index].info = info
                if info.cover, let (bytes, _) = try? await URLSession.shared.data(from: backend.endpoint("tracks/\(info.id)/cover")),
                   let image = NSImage(data: bytes) { coverCache[track.id] = image }
            } catch {
                tracks[index].error = error.localizedDescription
                tracks[index].selected = false
            }
        }
        message = rejected > 0 ? "本次有 \(rejected) 项格式暂不支持。" : ""
    }

    func play(_ track: Track) {
        guard let backend, let info = track.info else { return }
        if playing != track.id {
            player.replaceCurrentItem(with: AVPlayerItem(url: backend.endpoint("tracks/\(info.id)/audio")))
            playing = track.id
        }
        player.play()
    }

    func setCover(_ file: URL, for id: Track.ID) async {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        do {
            let image = try await Task.detached {
                let ext = file.pathExtension.lowercased()
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard ["jpg", "jpeg", "png"].contains(ext), size <= 16 * 1024 * 1024,
                      let image = NSImage(contentsOf: file) else {
                    throw NoticeError(message: "封面需为不超过 16 MB 的 JPEG 或 PNG。")
                }
                return image
            }.value
            tracks[index].coverImage = image
            tracks[index].coverFile = file
            message = "封面已预览，导出时写入。"
        } catch { message = error.localizedDescription }
    }

    func exportSelected() async {
        guard let backend, !working else { return }
        let ids = exportSelection.map(\.id)
        working = true
        defer { working = false }
        var count = 0
        for id in ids {
            guard let index = tracks.firstIndex(where: { $0.id == id }), let info = tracks[index].info else { continue }
            let track = tracks[index]
            do {
                let endpoint = backend.endpoint("tracks/\(info.id)/export", query: [
                    .init(name: "name", value: track.source.deletingPathExtension().lastPathComponent),
                    .init(name: "cover", value: track.coverFile == nil ? "0" : "1")
                ])
                let result = try await backend.submit(endpoint, file: track.coverFile)
                let directory = target ?? track.source.deletingLastPathComponent()
                tracks[index].output = try await backend.download("tracks/\(info.id)/export", to: directory,
                    name: result.outputName ?? "\(track.title).\(info.format)")
                tracks[index].info = result
                tracks[index].error = nil
                count += 1
            } catch { tracks[index].error = error.localizedDescription }
        }
        message = "已导出 \(count) / \(ids.count) 项。"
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

struct AudioControls: View {
    let player: AVPlayer

    private func timeLabel(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? Int(max(0, seconds)) : 0
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let duration = player.currentItem?.duration.seconds ?? 0
            let canSeek = duration.isFinite && duration > 0
            let now = player.currentTime().seconds
            let isPaused = player.timeControlStatus == .paused
            HStack(spacing: 10) {
                Button {
                    if isPaused {
                        if canSeek && now >= duration - 0.1 { player.seek(to: .zero) }
                        player.play()
                    } else {
                        player.pause()
                    }
                } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 18)
                }
                .accessibilityLabel(isPaused ? "播放" : "暂停")
                Text(timeLabel(now)).monospacedDigit()
                Slider(value: Binding(get: {
                    guard now.isFinite, canSeek else { return 0 }
                    return min(duration, max(0, now))
                }, set: { seconds in
                    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
                }), in: 0...(canSeek ? duration : 1))
                .disabled(!canSeek)
                .accessibilityLabel("试听进度")
                Text(canSeek ? timeLabel(duration) : "–:––").monospacedDigit()
            }
            .font(.caption)
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        }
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

struct Workbench: View {
    @StateObject var library = Library()

    var current: Track? { library.tracks.first { $0.id == library.selection } }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("导出队列").font(.largeTitle.bold())
                    Button("添加文件", systemImage: "plus") {
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = true
                        if panel.runModal() == .OK { Task { await library.add(panel.urls) } }
                    }.disabled(library.backend == nil || library.working).keyboardShortcut("o")
                    if library.tracks.isEmpty {
                        Spacer()
                        Text("拖拽 NCM 文件到此处").font(.title3).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                        Spacer()
                    } else {
                        List(selection: Binding(get: { library.selection }, set: { library.select($0) })) {
                            ForEach($library.tracks) { $track in
                                HStack(spacing: 8) {
                                    Toggle("选中 \(track.title)", isOn: $track.selected)
                                        .toggleStyle(.checkbox).labelsHidden().disabled(track.info == nil || track.output != nil)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.title).lineLimit(1).fontWeight(.medium)
                                        Text(track.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }.tag(track.id)
                            }
                        }
                    }
                }
                .padding(20).frame(minWidth: 280)
                .background(library.queueTarget ? Color.accentColor.opacity(0.10) : Color.clear)
                .onDrop(of: [.fileURL], isTargeted: $library.queueTarget) { providers in
                    droppedURLs(providers) { files in Task { await library.add(files) } }
                }
                if let track = current {
                    detail(track)
                } else {
                    Text("选择一首歌查看封面与试听").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).frame(minWidth: 270)
                }
            }
            Divider()
            HStack {
                Button(library.target?.lastPathComponent ?? "与源文件同目录") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK { library.target = panel.url }
                }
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
        .frame(minWidth: 710, minHeight: 540)
        .task { if library.backend == nil { await library.start() } }
    }

    func detail(_ track: Track) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(library.coverTarget ? 0.2 : 0.1))
                    if let image = track.coverImage ?? library.coverCache[track.id] {
                        Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        VStack(spacing: 9) {
                            Image(systemName: "photo").font(.largeTitle)
                            Text("拖入封面图片")
                        }.foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 205)
                .onDrop(of: [.fileURL], isTargeted: $library.coverTarget) { providers in
                    droppedURLs(providers) { urls in
                        if let image = urls.first { Task { await library.setCover(image, for: track.id) } }
                    }
                }
                HStack {
                    Button("选择封面") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.jpeg, .png]
                        if panel.runModal() == .OK, let url = panel.url { Task { await library.setCover(url, for: track.id) } }
                    }
                    if track.coverFile != nil {
                        Button("撤销换图") {
                            if let i = library.tracks.firstIndex(where: { $0.id == track.id }) {
                                library.tracks[i].coverFile = nil; library.tracks[i].coverImage = nil
                            }
                        }
                    }
                }
                Text(track.title).font(.title2.bold()).textSelection(.enabled)
                if let info = track.info {
                    Text(track.artist + " · " + (info.tags["album"] ?? "专辑未知")).foregroundStyle(.secondary)
                    Text("\(info.format.uppercased()) · \(info.sampleRate ?? "—") Hz · \(info.channels) 声道").font(.caption)
                    if library.playing == track.id {
                        AudioControls(player: library.player)
                    } else {
                        Button("试听", systemImage: "play.fill") { library.play(track) }
                    }
                    if let output = track.output {
                        HStack {
                            Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                            Button("另存原件归档") { Task { await library.archive(track) } }
                        }
                    }
                }
            }.padding(20)
        }.frame(minWidth: 270)
    }
}

struct DesktopApp: App {
    var body: some Scene {
        WindowGroup("媒体导出") { Workbench() }.defaultSize(width: 880, height: 650)
    }
}

@MainActor func runSmoke(_ files: [String]) async throws {
    let backend = try Backend.start()
    defer { backend.process.terminate(); backend.process.waitUntilExit() }
    let folder = URL(fileURLWithPath: files[0], isDirectory: true)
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
        library.select(first.id)
        library.play(first)
        guard let playingItem = library.player.currentItem else {
            throw NoticeError(message: "试听未准备。")
        }
        library.select(nil)
        library.select(first.id)
        guard library.selection == first.id, library.playing == first.id,
              library.player.currentItem === playingItem else {
            throw NoticeError(message: "空白选中或点击同一首导致试听被重置。")
        }
        library.select(second.id)
        guard library.selection == second.id, library.playing == nil, library.player.currentItem == nil else {
            throw NoticeError(message: "切换曲目后旧试听未停止。")
        }
        print("空白及同曲保持试听，换曲停止旧试听")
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
        library.tracks[0].selected = false
        guard library.queueSummary == "队列 3 项 · 已选 2 项" else {
            throw NoticeError(message: "取消勾选后没有更新选中数。")
        }
        print("分批加入 2+1：队列 3 项、已选 3 项；取消一项后已选 2 项")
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
