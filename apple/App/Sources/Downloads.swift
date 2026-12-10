import AGHorizonKit
import SwiftUI
import UIKit

/// Downloads for offline viewing (downloads.rs, downloads.js): movies and episodes saved on the phone, one at a time,
/// also while the app is in the background (the phone's own download service), laid out as Plex / Kodi / Jellyfin
/// expect and visible in the Files app:
///   Downloads/Movies/Title (Year)/Title (Year).mkv
///   Downloads/Series/Show/Season 01/Show - S01E02.mkv
/// The list keeps the provider's links (with the login), so it stays in the app's own data, never in file names.
@MainActor
final class Downloads: NSObject, ObservableObject {
    struct Entry: Codable, Identifiable, Hashable {
        enum State: String, Codable { case queued, downloading, paused, done, failed }
        var id: String
        var uid: String
        var pid: String
        var kind: Item.Kind
        var title: String
        var url: String
        var ua: String = ""
        var year: String = ""
        var poster: String = ""
        var seriesUid: String = ""
        var seriesName: String = ""
        var season: Int = 0
        var episode: Int = 0
        var epTitle: String = ""
        var file: String = ""          // under Downloads/
        var state: State = .queued
        var received: Int64 = 0
        var size: Int64 = 0
        var error: String = ""
        var tries: Int = 0
        var added: Double = 0

        var name: String { kind == .episode ? "\(seriesName) · \(String(format: "S%02dE%02d", season, episode))" : title }
        var fraction: Double { size > 0 ? min(1, Double(received) / Double(size)) : 0 }

        /// a playable item made from the download alone: it works offline and after the playlist changed
        var item: Item {
            var it = Item(uid: uid, pid: pid, id: "", kind: kind, name: kind == .episode ? (epTitle.isEmpty ? name : epTitle) : title)
            it.title = epTitle
            it.logo = poster
            it.year = year
            it.seriesUid = seriesUid
            it.seriesName = seriesName
            it.season = season
            it.num = episode
            it.url = DownloadPaths.folder.appendingPathComponent(file).absoluteString
            return it
        }
    }

    @Published private(set) var entries: [Entry] = []
    /// for the subtitles saved with a download: the languages and the OpenSubtitles account
    weak var model: AppModel?
    @Published private(set) var free: Int64 = 0

    private static var folder: URL { DownloadPaths.folder }
    private static var listFile: URL { DownloadPaths.listFile }

    static let sessionId = "app.aghorizon.swift.downloads"
    /// the phone hands back the background session's events through the app delegate
    static var backgroundDone: (() -> Void)?

    private let relay = SessionRelay()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c, delegate: relay, delegateQueue: nil)
    }()
    private var resumeData: [String: Data] = [:]
    private var lastSave = Date.distantPast

    override init() {
        super.init()
        if let d = try? Data(contentsOf: Self.listFile), let l = try? JSONDecoder().decode([Entry].self, from: d) { entries = l }
        relay.owner = self
        // what the phone was still downloading carries on; what it lost is started again
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                for i in self.entries.indices where self.entries[i].state == .downloading && !running.contains(self.entries[i].id) {
                    self.entries[i].state = .queued
                }
                self.next()
            }
        }
        refreshFree()
    }

    private func save(now: Bool = true) {
        guard now || Date().timeIntervalSince(lastSave) > 2 else { return }
        lastSave = Date()
        if let d = try? JSONEncoder().encode(entries) {
            try? d.write(to: Self.listFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func refreshFree() {
        let v = try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        free = v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: what is downloaded

    func entry(_ uid: String) -> Entry? { entries.first { $0.uid == uid } }

    /// the saved copy, when it is there: it plays instead of the stream
    func localURL(_ uid: String) -> URL? {
        guard let e = entry(uid), e.state == .done else { return nil }
        let u = Self.folder.appendingPathComponent(e.file)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// the subtitles saved next to a download: "Show - S01E02.no.srt" -> (file, "no")
    func savedSubtitles(_ uid: String) -> [(url: URL, lang: String)] {
        guard let e = entry(uid), e.state == .done else { return [] }
        let video = Self.folder.appendingPathComponent(e.file)
        let base = video.deletingPathExtension().lastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(at: video.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "srt" && $0.lastPathComponent.hasPrefix(base + ".") }
            .map { f in (f, f.deletingPathExtension().pathExtension.lowercased()) }
            .sorted { $0.lang < $1.lang }
    }

    /// Subtitles from OpenSubtitles saved next to a finished download, in each language wanted that isn't there yet
    /// (subtitles.js): they play offline too, and Plex / Kodi find them.
    func fetchSubtitles(_ id: String) async {
        guard let model, let e = entries.first(where: { $0.id == id }), e.state == .done,
              PlayerController.openSubtitles.available, !model.osUser.isEmpty, !model.osPassword.isEmpty else { return }
        let have = Set(savedSubtitles(e.uid).map(\.lang))
        let owner = e.kind == .episode ? model.item(e.seriesUid) : model.item(e.uid)
        let video = Self.folder.appendingPathComponent(e.file)
        for lang in model.subSearchList.prefix(3) where !have.contains(lang) {
            var found: [OpenSubtitles.Result] = []
            for q in OpenSubtitles.queries(e.item, tmdb: owner?.tmdb ?? "", languages: [lang]) {
                found = (try? await PlayerController.openSubtitles.search(q)) ?? []
                if !found.isEmpty { break }
            }
            guard let best = OpenSubtitles.rank(found, languages: [lang]).first,
                  let r = try? await PlayerController.openSubtitles.download(best.fileId, user: model.osUser, pass: model.osPassword) else { continue }
            let file = video.deletingPathExtension().appendingPathExtension("\(lang).srt")
            try? r.srt.write(to: file)
            if r.remaining == 0 { break }   // no downloads left today
        }
    }

    static func canDownload(_ it: Item) -> Bool {
        (it.kind == .movie || it.kind == .episode) && it.url.lowercased().hasPrefix("http")
            && it.url.range(of: #"\.m3u8?(\?|$)"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    // MARK: adding, stopping, removing

    func add(_ it: Item, playlist p: Playlist, series: Item? = nil) {
        guard Self.canDownload(it), entry(it.uid) == nil else { return }
        var e = Entry(id: TextTools.randomId(), uid: it.uid, pid: it.pid, kind: it.kind, title: it.name, url: it.url, ua: p.ua)
        e.year = it.year
        e.added = AppModel.now
        let ext = it.ext.isEmpty ? (TextTools.ext(it.url).isEmpty ? "mp4" : TextTools.ext(it.url)) : it.ext
        if it.kind == .episode {
            e.seriesUid = it.seriesUid
            e.seriesName = it.seriesName.isEmpty ? (series?.name ?? "Series") : it.seriesName
            e.season = it.season
            e.episode = it.num
            e.epTitle = it.title
            e.poster = series?.logo ?? it.seriesLogo
            let show = Self.safe(e.seriesName)
            e.file = "Series/\(show)/Season \(String(format: "%02d", max(1, it.season)))/\(show) - \(String(format: "S%02dE%02d", it.season, it.num)).\(ext)"
        } else {
            e.poster = it.logo
            let t = Self.safe(it.year.isEmpty ? it.name : "\(it.name) (\(it.year))")
            e.file = "Movies/\(t)/\(t).\(ext)"
        }
        entries.append(e)
        save()
        next()
    }

    /// a name a folder can have
    static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let t = s.components(separatedBy: bad).joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return t.isEmpty ? "Untitled" : String(t.prefix(120))
    }

    func pause(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .downloading || entries[i].state == .queued else { return }
        entries[i].state = .paused
        save()
        session.getAllTasks { tasks in
            for t in tasks where t.taskDescription == id {
                (t as? URLSessionDownloadTask)?.cancel(byProducingResumeData: { data in
                    Task { @MainActor in if let data { self.resumeData[id] = data } }
                })
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self.next()
        }
    }

    func resume(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .paused || entries[i].state == .failed else { return }
        entries[i].state = .queued
        entries[i].error = ""
        entries[i].tries = 0
        save()
        next()
    }

    func remove(_ id: String) {
        guard let e = entries.first(where: { $0.id == id }) else { return }
        session.getAllTasks { tasks in for t in tasks where t.taskDescription == id { t.cancel() } }
        for s in savedSubtitles(e.uid) { try? FileManager.default.removeItem(at: s.url) }
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(e.file))
        // the empty folders go too
        var dir = Self.folder.appendingPathComponent(e.file).deletingLastPathComponent()
        while dir.path.count > Self.folder.path.count,
              (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.allSatisfy({ $0 == "poster.jpg" || $0 == ".DS_Store" }) == true {
            try? FileManager.default.removeItem(at: dir)
            dir = dir.deletingLastPathComponent()
        }
        resumeData[id] = nil
        entries.removeAll { $0.id == id }
        save()
        refreshFree()
        next()
    }

    /// Settings › Downloads: wait while a stream plays (on unless switched off)
    static var pauseWhileWatching: Bool {
        get { UserDefaults.standard.object(forKey: "agh.dlPauseWhileWatching") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "agh.dlPauseWhileWatching") }
    }

    /// waiting for the player: a stream from the provider is playing
    @Published private(set) var held = false

    /// on: the download running stops where it is, and waits with the others; off: they carry on
    func hold(_ on: Bool) {
        let on = on && Self.pauseWhileWatching
        guard on != held else { return }
        held = on
        guard on else { next(); return }
        for i in entries.indices where entries[i].state == .downloading {
            let id = entries[i].id
            entries[i].state = .queued
            session.getAllTasks { tasks in
                for t in tasks where t.taskDescription == id {
                    (t as? URLSessionDownloadTask)?.cancel(byProducingResumeData: { data in
                        Task { @MainActor in if let data { self.resumeData[id] = data } }
                    })
                }
            }
        }
        save()
    }

    /// one at a time: the next one waiting starts (not while held)
    private func next() {
        guard !held, !entries.contains(where: { $0.state == .downloading }),
              let i = entries.firstIndex(where: { $0.state == .queued }) else { return }
        let e = entries[i]
        entries[i].state = .downloading
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: e.id) {
            task = session.downloadTask(withResumeData: data)
        } else {
            guard let u = URL(string: e.url) else { fail(e.id, "Not a link that can be downloaded"); return }
            var r = URLRequest(url: u)
            if !e.ua.isEmpty { r.setValue(e.ua, forHTTPHeaderField: "User-Agent") }
            task = session.downloadTask(with: r)
        }
        task.taskDescription = e.id
        task.resume()
        save()
    }

    private func fail(_ id: String, _ message: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].state = .failed
        entries[i].error = message
        save()
        next()
    }

    // MARK: from the session

    fileprivate func progress(_ id: String, received: Int64, total: Int64) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .downloading else { return }
        entries[i].received = received
        if total > 0 { entries[i].size = total }
        save(now: false)
    }

    fileprivate func finished(_ id: String, staged: URL?, status: Int, error: String?, resume: Data?) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            return
        }
        // paused, or waiting while a stream plays: kept to go on from where it stopped
        if entries[i].state == .paused || (held && entries[i].state == .queued) {
            if let resume { resumeData[id] = resume }
            return
        }
        if let staged, (200..<300).contains(status) {
            let dest = Self.folder.appendingPathComponent(entries[i].file)
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: staged, to: dest)
                let bytes: Int? = (try? dest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                let size = bytes.map { Int64($0) } ?? entries[i].received
                entries[i].state = .done
                entries[i].size = size
                entries[i].received = size
                savePoster(entries[i])
                Task { await fetchSubtitles(id) }
            } catch {
                entries[i].state = .failed
                entries[i].error = "Couldn’t save the file: \(error.localizedDescription)"
            }
            save()
            refreshFree()
            next()
            return
        }
        if let staged { try? FileManager.default.removeItem(at: staged) }
        // a dropped connection: tried again where it stopped, a few times
        if let resume, entries[i].tries < 3 {
            entries[i].tries += 1
            entries[i].state = .queued
            resumeData[id] = resume
            save()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self.next()
            }
            return
        }
        fail(id, error ?? (status == 0 ? "The download stopped" : "The provider answered HTTP \(status)"))
    }

    private func savePoster(_ e: Entry) {
        guard let u = URL(string: e.poster), u.scheme?.hasPrefix("http") == true else { return }
        let dir = Self.folder.appendingPathComponent(e.file).deletingLastPathComponent()
        let target = e.kind == .episode ? dir.deletingLastPathComponent() : dir
        let file = target.appendingPathComponent("poster.jpg")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        Task.detached {
            if let r = try? await URLSession.shared.data(from: u) { try? r.0.write(to: file) }
        }
    }

    /// the session's events: the file is moved out of the phone's temporary place at once, as it must be
    private final class SessionRelay: NSObject, URLSessionDownloadDelegate {
        weak var owner: Downloads?
        private var staged: [Int: (URL, Int)] = [:]
        private let lock = NSLock()

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard let id = downloadTask.taskDescription else { return }
            Task { @MainActor in self.owner?.progress(id, received: totalBytesWritten, total: totalBytesExpectedToWrite) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let id = downloadTask.taskDescription else { return }
            let to = DownloadPaths.incoming.appendingPathComponent(id)
            try? FileManager.default.removeItem(at: to)
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            if (try? FileManager.default.moveItem(at: location, to: to)) != nil {
                lock.lock(); staged[downloadTask.taskIdentifier] = (to, status); lock.unlock()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let id = task.taskDescription else { return }
            lock.lock(); let s = staged.removeValue(forKey: task.taskIdentifier); lock.unlock()
            let ns = error as NSError?
            let resume = ns?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            let cancelled = ns?.code == NSURLErrorCancelled
            let status = s?.1 ?? (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let message = cancelled ? nil : error?.localizedDescription
            Task { @MainActor in
                guard let owner = self.owner else { return }
                if cancelled && s == nil && resume == nil && owner.entries.first(where: { $0.id == id })?.state != .downloading { return }
                owner.finished(id, staged: s?.0, status: status, error: message, resume: resume)
            }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            Task { @MainActor in
                Downloads.backgroundDone?()
                Downloads.backgroundDone = nil
            }
        }
    }
}

/// where downloads are kept
enum DownloadPaths {
    static let folder: URL = {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// finished files wait here until the list says where they go
    static let incoming: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let listFile: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("downloads.json")
    }()
}

/// the app delegate: the phone wakes the app when background downloads finish
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == Downloads.sessionId { Downloads.backgroundDone = completionHandler } else { completionHandler() }
    }
}

func formatBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

/// More › Downloads
struct DownloadsView: View {
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false
    @EnvironmentObject private var downloads: Downloads
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        List {
            Section {
                if downloads.entries.isEmpty {
                    Text("Nothing downloaded. A movie’s page and a series’ episodes have a download button: what is downloaded plays without the internet.")
                        .foregroundStyle(Theme.muted)
                }
                ForEach(downloads.entries.sorted { $0.added > $1.added }) { e in
                    Button {
                        if e.state == .done {
                            let all = downloads.entries.filter { $0.state == .done && $0.kind == .episode && $0.seriesUid == e.seriesUid && e.kind == .episode }
                                .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
                            let later = all.drop { $0.id != e.id }.dropFirst().map(\.item)
                            player.play(e.item, queue: Array(later))
                        }
                    } label: { row(e) }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Delete", role: .destructive) { downloads.remove(e.id) }
                        if e.state == .downloading || e.state == .queued { Button("Pause") { downloads.pause(e.id) } }
                        if e.state == .paused || e.state == .failed { Button("Resume") { downloads.resume(e.id) }.tint(Theme.accent) }
                        if e.state == .done { Button("Subtitles") { Task { await downloads.fetchSubtitles(e.id) } }.tint(.blue) }
                    }
                }
                if !downloads.entries.isEmpty {
                    Text("\(formatBytes(downloads.free)) free on this phone · also in the Files app, under AG Horizon").font(.ag(13)).foregroundStyle(Theme.muted)
                }
            }
            .listRowBackground(Theme.panel)
        }
        .agForm()
        .agTitle("Downloads", root: root)
    }

    private func row(_ e: Downloads.Entry) -> some View {
        HStack(spacing: 12) {
            Artwork(url: e.poster, name: e.name).frame(width: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(e.name).font(.ag(14, .semibold)).lineLimit(2)
                switch e.state {
                case .done: Text(formatBytes(e.size)).font(.ag(12)).foregroundStyle(Theme.muted)
                case .downloading:
                    ProgressLine(fraction: e.fraction)
                    Text(e.size > 0 ? "\(formatBytes(e.received)) of \(formatBytes(e.size))" : formatBytes(e.received))
                        .font(.ag(12)).foregroundStyle(Theme.muted)
                case .queued: Text(downloads.held ? "Waiting while you watch" : "Waiting").font(.ag(12)).foregroundStyle(Theme.muted)
                case .paused: Text("Paused · \(formatBytes(e.received))").font(.ag(12)).foregroundStyle(Theme.muted)
                case .failed: Text(e.error.isEmpty ? "Failed" : e.error).font(.ag(12)).foregroundStyle(Theme.red).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if e.state == .done { Image(systemName: "play.circle.fill").font(.ag(22)).foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
    }
}

/// a title's download button: download, its progress, or downloaded
struct DownloadButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var downloads: Downloads
    var item: Item
    var series: Item?

    var body: some View {
        if Downloads.canDownload(item) {
            let e = downloads.entry(item.uid)
            Button {
                if let e {
                    if e.state == .paused || e.state == .failed { downloads.resume(e.id) }
                } else if let p = model.playlist(item.pid) {
                    Task { downloads.add(await model.library.bestURL(item), playlist: p, series: series) }
                }
            } label: {
                switch e?.state {
                case .done?: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                case .downloading?: ProgressView(value: e?.fraction ?? 0).progressViewStyle(.circular).frame(width: 20, height: 20)
                case .queued?: Image(systemName: "clock")
                case .paused?, .failed?: Image(systemName: "exclamationmark.arrow.circlepath")
                case nil: Image(systemName: "arrow.down.circle")
                }
            }
            .accessibilityLabel(e == nil ? "Download" : "Downloaded")
        }
    }
}

/// an episode's mark in the list: downloading, or downloaded
struct DownloadMark: View {
    @EnvironmentObject private var downloads: Downloads
    var uid: String

    var body: some View {
        switch downloads.entry(uid)?.state {
        case .done?: Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.muted)
        case .downloading?, .queued?: Image(systemName: "arrow.down.circle.dotted").foregroundStyle(Theme.muted)
        default: EmptyView()
        }
    }
}
