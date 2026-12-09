import AGHorizonKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Sync (sync.js syncSettingsCard)
struct SyncView: View {
    @EnvironmentObject private var sync: SyncService
    @State private var mode = "cloud"
    @State private var joining = false
    @State private var typed = ""
    @State private var working = false
    @State private var showCode = false
    @State private var choosingFolder = false
    @State private var confirm: Confirm?

    enum Confirm: Identifiable {
        case newCode, off, delete
        var id: Int { hashValue }
    }

    var body: some View {
        Form {
            Section {
                Text("Keeps Recently viewed, where you stopped and your favorites the same on every device you use. It’s encrypted on this device with your sync code before it leaves, so nobody else can read it, not even AG Horizon. Playlists and logins aren’t synced: add the same playlist on each device.")
                    .font(.ag(13)).foregroundStyle(Theme.muted)
            }
            .listRowBackground(Theme.panel)
            if sync.on { onSections } else { offSections }
            if !sync.message.isEmpty {
                Section { Text(sync.message).foregroundStyle(Theme.red) }
                .listRowBackground(Theme.panel)
            }
        }
        .agForm()
        .disabled(working)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let u) = r { sync.setFolder(u) }
        }
        .alert(item: $confirm) { c in
            switch c {
            case .newCode:
                return Alert(title: Text("Make a new sync code?"),
                             message: Text("Your other devices stop syncing until you enter the new code on them."),
                             primaryButton: .default(Text("Make a new code")) { run { await sync.changeCode(); showCode = true } },
                             secondaryButton: .cancel())
            case .off:
                return Alert(title: Text("Turn sync off on this device?"),
                             message: Text("Your history, progress and favorites stay here. Your other devices keep syncing with each other."),
                             primaryButton: .default(Text("Turn off")) { run { await sync.stop(everywhere: false) } },
                             secondaryButton: .cancel())
            case .delete:
                return Alert(title: Text("Delete the synced data?"),
                             message: Text("This deletes the encrypted copy and turns sync off here. Your other devices stop syncing. What each device has stays on it."),
                             primaryButton: .destructive(Text("Delete")) { run { await sync.stop(everywhere: true) } },
                             secondaryButton: .cancel())
            }
        }
    }

    private func run(_ f: @escaping () async -> Void) {
        working = true
        Task {
            await f()
            working = false
        }
    }

    @ViewBuilder private var offSections: some View {
        Section("Where to keep it") {
            Picker("Where", selection: $mode) {
                Text("AG Horizon cloud").tag("cloud")
                Text("A synced folder").tag("folder")
            }
            .pickerStyle(.segmented)
            Text(mode == "cloud" ? "On AG Horizon’s sync server, encrypted. Works wherever you are."
                 : "In a folder iCloud Drive, Dropbox or another service already syncs. Pick the same folder on each device.")
                .font(.ag(13)).foregroundStyle(Theme.muted)
            if mode == "folder" {
                Button(sync.folderName.isEmpty ? "Choose folder…" : "Folder: \(sync.folderName)") { choosingFolder = true }
            }
        }
        .listRowBackground(Theme.panel)
        let ready = mode == "cloud" || !sync.folderName.isEmpty
        Section {
            if joining {
                TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXX", text: $typed)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.body.monospaced())
                Button("Connect") { run { if await sync.join(typed, mode: mode) { joining = false } } }
                Button("Cancel", role: .cancel) { joining = false }
            } else {
                Button("Create a sync code") { run { await sync.create(mode: mode); showCode = true } }.disabled(!ready)
                Button("I have a code") { joining = true }.disabled(!ready)
            }
        } header: {
            Text("Turn on sync")
        } footer: {
            Text("Create a code on the first device, then enter it on the others.")
        }
        .listRowBackground(Theme.panel)
    }

    @ViewBuilder private var onSections: some View {
        Section {
            if let l = sync.cfg.last {
                if l.ok {
                    Text("Last synced \(Date(timeIntervalSince1970: l.at / 1000).formatted(.relative(presentation: .named))) · \(sync.cfg.mode == "folder" ? "A synced folder" : "AG Horizon cloud")")
                } else {
                    Text("Couldn’t sync: \(l.error ?? "")").foregroundStyle(Theme.red)
                }
            } else {
                Text("Starting…")
            }
            Button(sync.busy ? "Syncing…" : "Sync now") { Task { await sync.cycle(full: true) } }.disabled(sync.busy)
        } header: { Text(sync.cfg.last?.ok == false ? "Sync has a problem" : "Sync is on") }
        .listRowBackground(Theme.panel)
        Section {
            Text(showCode ? sync.code : String(sync.code.prefix(4)) + String(sync.code.dropFirst(4).map { $0 == "-" ? "-" : "•" }))
                .font(.body.monospaced()).textSelection(.enabled)
            Button(showCode ? "Hide" : "Show") { showCode.toggle() }
            Button("Copy") { UIPasteboard.general.string = sync.code }
        } header: { Text("Sync code") } footer: {
            Text("Enter it on your other devices: Sync › I have a code. Anyone with this code can read what you sync, so keep it like a password.")
        }
        .listRowBackground(Theme.panel)
        Section("Devices") {
            let devs = sync.cfg.devices.sorted { a, b in
                if (a.key == sync.cfg.device) != (b.key == sync.cfg.device) { return a.key == sync.cfg.device }
                return (SyncTime.ms(a.value.at) ?? 0) > (SyncTime.ms(b.value.at) ?? 0)
            }
            ForEach(devs, id: \.key) { id, d in
                HStack {
                    VStack(alignment: .leading) {
                        Text(d.name) + Text(id == sync.cfg.device ? "  · This device" : "").foregroundColor(.secondary)
                        Text(d.bad != nil ? "Its data can’t be read with this code"
                             : "Synced \(Date(timeIntervalSince1970: (SyncTime.ms(d.at) ?? 0) / 1000).formatted(.relative(presentation: .named)))")
                            .font(.ag(12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if id != sync.cfg.device {
                        Button(role: .destructive) { run { await sync.removeDevice(id) } } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .listRowBackground(Theme.panel)
        Section {
            Button("New code") { confirm = .newCode }
            Button("Turn off") { confirm = .off }
            Button("Delete synced data", role: .destructive) { confirm = .delete }
        } header: { Text("Stop or start over") } footer: { Text("A new code shuts out every device that only knows the old one.") }
        .listRowBackground(Theme.panel)
    }
}

/// Settings › Profiles (profiles.js)
struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newName = ""
    @State private var deleting: AppModel.Profile?

    var body: some View {
        Form {
            Section {
                ForEach(model.profiles) { p in
                    HStack {
                        ProfileAvatar(profile: p)
                        TextField("Name", text: Binding(get: { p.name }, set: { model.renameProfile(p.id, $0) }))
                        if p.id == model.profileId {
                            Text("This one").font(.ag(12)).foregroundStyle(Theme.muted)
                        } else {
                            Button("Switch to") { model.switchProfile(p.id) }.buttonStyle(.borderless)
                        }
                        if p.id != "main" {
                            Button(role: .destructive) { deleting = p } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                HStack {
                    TextField("Name", text: $newName)
                    Button("Add profile") { model.addProfile(newName); newName = "" }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Each profile has its own history, favorites, Continue watching, reminders, teams and languages. Playlists and settings are shared. With sync on, profiles and what is in them sync too.")
            }
            .listRowBackground(Theme.panel)
            Section {
                Picker("Start as", selection: Binding(get: { model.profileDefault }, set: { model.profileDefault = $0 })) {
                    Text("Ask who’s watching").tag("")
                    ForEach(model.profiles) { Text($0.name).tag($0.id) }
                }
            } footer: { Text("On this device only.") }
            .listRowBackground(Theme.panel)
        }
        .agForm()
        .alert(item: $deleting) { p in
            Alert(title: Text("Delete \(p.name)?"), message: Text("Its history, favorites and reminders go too, on every device it syncs with."),
                  primaryButton: .destructive(Text("Delete")) { model.deleteProfile(p.id) }, secondaryButton: .cancel())
        }
    }
}

struct ProfileAvatar: View {
    @EnvironmentObject private var model: AppModel
    var profile: AppModel.Profile
    var size: CGFloat = 32

    static let colors: [Color] = ["#f2765a", "#5b8def", "#3fbf8f", "#c77dff", "#f2b84b", "#ef5d8f", "#4cc3d9", "#a3b86c"].map { (hex: String) -> Color in
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }

    var body: some View {
        let i = max(0, model.profiles.firstIndex(of: profile) ?? 0)
        ZStack {
            Circle().fill(Self.colors[i % Self.colors.count])
            Text(String(TextTools.initials(profile.name).prefix(1))).font(.ag(size * 0.45, .bold)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

/// at start, when there are several profiles and this device has no "Start as"
struct WhoIsWatching: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 28) {
            Text("Who’s watching?").font(.ag(30, .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 20)], spacing: 20) {
                ForEach(model.profiles) { p in
                    Button {
                        model.switchProfile(p.id)
                        dismiss()
                    } label: {
                        VStack(spacing: 8) {
                            ProfileAvatar(profile: p, size: 84)
                            Text(p.name).font(.ag(16, .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            Text("Always start as one of them on this device: More › Profiles.").font(.ag(13)).foregroundStyle(Theme.muted)
        }
        .padding()
    }
}
