import AGHorizonKit
import SwiftUI
import UniformTypeIdentifiers

/// Playlists, and the rest that doesn't have a tab
struct MoreView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: SyncService
    @State private var adding = false

    var body: some View {
        List {
            Section("Playlists") {
                ForEach(model.playlists) { p in
                    NavigationLink {
                        PlaylistEditor(playlist: p)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            StatusText(state: model.status[p.id]).font(.caption).lineLimit(2)
                            switch model.guideState[p.id] {
                            case .ok?: Text("TV guide: \(model.guides[p.id]?.channelCount ?? 0) channels").font(.caption).foregroundStyle(.secondary)
                            case .loading?: Text("TV guide: loading…").font(.caption).foregroundStyle(.secondary)
                            case .failed(let m)?: Text("TV guide: \(m)").font(.caption).foregroundStyle(.orange).lineLimit(2)
                            case nil: EmptyView()
                            }
                        }
                    }
                }
                Button { adding = true } label: { Label("Add playlist", systemImage: "plus") }
            }
            Section {
                NavigationLink(value: Page.topRated) { Label("Top rated", systemImage: "star") }
                NavigationLink { RemindersView() } label: { Label("Reminders", systemImage: "bell") }
                NavigationLink { DownloadsView() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                NavigationLink { MultiviewView() } label: { Label("Multi view", systemImage: "square.grid.2x2") }
                NavigationLink { FootballView() } label: { Label("Football", systemImage: "soccerball") }
            }
            Section("Settings") {
                NavigationLink { LanguagesView() } label: { Label("Languages and subtitles", systemImage: "captions.bubble") }
                NavigationLink { HiddenCategoriesView() } label: { Label("Hidden categories", systemImage: "eye.slash") }
                NavigationLink { PlayerSettingsView() } label: { Label("Player", systemImage: "play.rectangle") }
            }
            Section {
                NavigationLink { ProfilesView() } label: {
                    HStack {
                        ProfileAvatar(profile: model.currentProfile, size: 26)
                        Text("Profiles")
                        Spacer()
                        Text(model.currentProfile.name).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { SyncView() } label: {
                    HStack {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        Text(sync.on ? "On" : "Off").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("Reload all playlists") {
                    Task {
                        await model.loadAll(force: true)
                        await model.loadGuides(force: true)
                    }
                }
                Button("Clear Recently viewed", role: .destructive) { model.clearRecent() }
                    .disabled(model.recent.isEmpty)
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                Text("The new AG Horizon app, written in Swift. TV guide, sync, profiles and the rest are on their way.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("More")
        .sheet(isPresented: $adding) {
            NavigationStack { PlaylistEditor(playlist: nil) }
        }
    }
}

/// adding or changing a playlist: an Xtream account, an M3U link or an M3U file
struct PlaylistEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let original: Playlist?
    @State private var p: Playlist
    @State private var link = ""
    @State private var fileText: String?
    @State private var importing = false
    @State private var checking = false
    @State private var checkResult: String?
    @State private var confirmDelete = false

    init(playlist: Playlist?) {
        original = playlist
        _p = State(initialValue: playlist ?? Playlist(name: "", type: .xtream))
    }

    private var valid: Bool {
        switch p.type {
        case .xtream: return !Xtream.normServer(p.server).isEmpty && !p.username.isEmpty && !p.password.isEmpty
        case .m3u: return URL(string: p.url)?.scheme != nil
        case .file: return fileText != nil || original?.type == .file
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $p.name)
                Picker("Type", selection: $p.type) {
                    Text("Xtream Codes").tag(Playlist.Kind.xtream)
                    Text("M3U link").tag(Playlist.Kind.m3u)
                    Text("M3U file").tag(Playlist.Kind.file)
                }
            }
            switch p.type {
            case .xtream:
                Section {
                    TextField("Paste a get.php or player_api.php link", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: link) { t in
                            if let x = Xtream.parseLink(t) {
                                p.server = x.server
                                p.username = x.username
                                p.password = x.password
                                link = ""
                            }
                        }
                } footer: { Text("Or fill in the fields below.") }
                Section("Account") {
                    TextField("Server, e.g. http://provider.example:8080", text: $p.server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $p.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $p.password)
                    Picker("Live streams as", selection: $p.format) {
                        Text("HLS (m3u8)").tag("m3u8")
                        Text("MPEG-TS").tag("ts")
                    }
                    Button(checking ? "Checking…" : "Check the login") { check() }.disabled(!valid || checking)
                    if let checkResult { Text(checkResult).font(.footnote).foregroundStyle(.secondary) }
                }
            case .m3u:
                Section("Link") {
                    TextField("https://…/playlist.m3u", text: $p.url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            case .file:
                Section("File") {
                    Button(fileText != nil ? "Chosen: \(p.fileName)" : original?.type == .file ? "Choose again (\(p.fileName))" : "Choose a file…") {
                        importing = true
                    }
                }
            }
            Section("Optional") {
                TextField("TV guide link (XMLTV)", text: $p.epgUrl)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("User agent the provider wants", text: $p.ua)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if original != nil {
                Section {
                    Button("Remove playlist", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(original == nil ? "Add playlist" : "Edit playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if original == nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .text, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) {
                fileText = String(decoding: d, as: UTF8.self)
                p.fileName = url.lastPathComponent
                if p.name.isEmpty { p.name = url.deletingPathExtension().lastPathComponent }
            }
        }
        .confirmationDialog("Remove \(p.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let original { model.remove(original) }
                dismiss()
            }
        }
    }

    private func check() {
        checking = true
        checkResult = nil
        let candidate = p
        Task {
            do { checkResult = try await model.library.check(candidate) } catch { checkResult = error.localizedDescription }
            checking = false
        }
    }

    private func save() {
        var x = p
        x.server = x.type == .xtream ? Xtream.normServer(x.server) : x.server
        x.url = x.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.name.trimmingCharacters(in: .whitespaces).isEmpty {
            x.name = x.type == .xtream ? (URL(string: x.server)?.host ?? "Playlist") : (URL(string: x.url)?.host ?? x.fileName)
        }
        model.save(x, fileText: x.type == .file ? fileText : nil)
        dismiss()
    }
}
