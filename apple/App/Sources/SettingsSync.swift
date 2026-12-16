import AGHorizonKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings › Sync (sync.js syncSettingsCard)
struct SyncView: View {
    @EnvironmentObject private var sync: SyncService
    @EnvironmentObject private var discover: Discover
    @State private var copied = false
    @State private var mode = "cloud"
    @State private var joining = false
    @State private var typed = ""
    @State private var working = false
    @State private var showCode = false
    @State private var choosingFolder = false
    @State private var confirm: Confirm?
    @State private var name = ""

    enum Confirm: Identifiable {
        case newCode, off, delete
        var id: Int { hashValue }
    }

    var body: some View {
        ScrollView {
            SetCard {
                SetRow(title: "Sync between your devices",
                       sub: "Keeps Recently viewed, where you stopped and your favorites the same on every device you use. It’s encrypted on this device with your sync code before it leaves, so nobody else can read it, not even AG Horizon. Playlists and logins aren’t synced: add the same playlist on each device.",
                       first: true)
                if sync.on { onRows } else { offRows }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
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

    @ViewBuilder private var message: some View {
        if !sync.message.isEmpty {
            Text(sync.message).font(.ag(13)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func run(_ f: @escaping () async -> Void) {
        working = true
        Task {
            await f()
            working = false
        }
    }

    @ViewBuilder private var offRows: some View {
        SetRow(title: "Where to keep it",
               sub: mode == "cloud" ? "On AG Horizon’s sync server, encrypted. Works wherever you are."
                   : "In a folder your cloud storage already syncs, like iCloud Drive or Dropbox. Encrypted, and no AG Horizon server involved.") {
            Seg(options: [("cloud", "AG Horizon cloud"), ("folder", "A synced folder")], value: $mode)
        }
        if mode == "folder" {
            SetRow(title: "Folder", sub: sync.folderName.isEmpty ? "None chosen yet. Pick the same synced folder on each device." : sync.folderName) {
                Button(sync.folderName.isEmpty ? "Choose folder…" : "Change") { choosingFolder = true }.buttonStyle(.agGhost)
            }
        }
        let ready = mode == "cloud" || !sync.folderName.isEmpty
        if joining {
            SetRow(title: "Enter the sync code", sub: "From Settings › Sync on the device where sync is on.") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXX", text: $typed)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.system(size: 16, design: .monospaced)).agInput()
                    message
                    HStack(spacing: 10) {
                        Button("Connect") { run { if await sync.join(typed, mode: mode) { joining = false } } }
                            .buttonStyle(.agAccent).disabled(typed.isEmpty)
                        Button("Cancel") { joining = false; sync.message = "" }.buttonStyle(.agGhost)
                    }
                }
            }
        } else {
            SetRow(title: "Turn on sync", sub: "Create a code on the first device, then enter it on the others.") {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    HStack(spacing: 10) {
                        Button("Create a sync code") { run { await sync.create(mode: mode); showCode = true } }
                            .buttonStyle(.agAccent).disabled(!ready)
                        Button("I have a code") { joining = true; sync.message = "" }.buttonStyle(.agGhost).disabled(!ready)
                    }
                }
            }
        }
    }

    private func ago(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000).formatted(.relative(presentation: .named))
    }

    @ViewBuilder private var onRows: some View {
        let last = sync.cfg.last
        let where_ = sync.cfg.mode == "folder" ? "A synced folder" : "AG Horizon cloud"
        SetRow(title: last?.ok == false ? "Sync has a problem" : "Sync is on",
               sub: last.map { $0.ok ? "Last synced \(ago($0.at)) · \(where_)" : "" } ?? "Starting…") {
            VStack(alignment: .leading, spacing: 10) {
                if let last, !last.ok {
                    Text("Couldn’t sync \(ago(last.at)): \(last.error ?? "")").font(.ag(13)).foregroundStyle(Theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                message
                Button(sync.busy ? "Syncing…" : "Sync now") { Task { await sync.cycle(full: true) } }
                    .buttonStyle(.agGhost).disabled(sync.busy)
            }
        }
        SetRow(title: "Sync code",
               sub: "Enter it on your other devices: Settings › Sync › I have a code. Anyone with this code can read what you sync, so keep it like a password.") {
            VStack(alignment: .leading, spacing: 10) {
                Text(showCode ? sync.code : String(sync.code.prefix(4)) + String(sync.code.dropFirst(4).map { $0 == "-" ? "-" : "•" }))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                    .textSelection(.enabled).agInput()
                HStack(spacing: 10) {
                    Button(showCode ? "Hide" : "Show") { showCode.toggle() }.buttonStyle(.agGhost)
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = sync.code
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        discover.notice = "Sync code copied"
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            copied = false
                        }
                    }
                    .buttonStyle(.agGhost)
                }
            }
        }
        let devs = sync.cfg.devices.sorted { a, b in
            if (a.key == sync.cfg.device) != (b.key == sync.cfg.device) { return a.key == sync.cfg.device }
            return (SyncTime.ms(a.value.at) ?? 0) > (SyncTime.ms(b.value.at) ?? 0)
        }
        SetRow(title: "Devices", sub: devs.count == 1 ? "Only this one so far." : "\(devs.count) devices use this code.") {
            VStack(spacing: 8) {
                ForEach(devs, id: \.key) { id, d in
                    HStack(spacing: 12) {
                        Image(systemName: "display").font(.system(size: 15)).foregroundStyle(Theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(d.name).font(.ag(15, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                if id == sync.cfg.device {
                                    Text("This device").font(.ag(11, .semibold)).foregroundStyle(Theme.muted)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(Theme.panel3, in: SwiftUI.Capsule())
                                }
                            }
                            Text(d.bad != nil ? "Its data can’t be read with this code" : "Synced \(ago(SyncTime.ms(d.at) ?? 0))")
                                .font(.ag(12)).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                        if id != sync.cfg.device {
                            Button { run { await sync.removeDevice(id) } } label: {
                                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.red)
                                    .frame(width: 33, height: 33)
                            }
                            .accessibilityLabel("Remove \(d.name)")
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        SetRow(title: "This device’s name", sub: "How it shows in the list of devices on your others.") {
            HStack(spacing: 10) {
                TextField(UIDevice.current.name, text: $name)
                    .textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit { run { await sync.rename(name) } }
                    .font(.ag(15)).agInput()
                Button("Save") { run { await sync.rename(name) } }
                    .buttonStyle(.agGhost).disabled(name.trimmingCharacters(in: .whitespaces) == sync.deviceName)
            }
            .onAppear { name = sync.deviceName }
        }
        SetRow(title: "Stop or start over", sub: "A new code shuts out every device that only knows the old one.") {
            FlowLayout(spacing: 8) {
                Button("New code") { confirm = .newCode }.buttonStyle(.agGhost)
                Button("Turn off") { confirm = .off }.buttonStyle(.agGhost)
                Button { confirm = .delete } label: { Text("Delete synced data").foregroundStyle(Theme.red) }.buttonStyle(.agGhost)
            }
        }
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
            // as many columns as there are profiles (up to three), so the grid sits in the middle
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 22), count: model.profiles.count == 4 ? 2 : max(1, min(3, model.profiles.count))),
                      spacing: 22) {
                ForEach(model.profiles) { p in
                    Button {
                        model.switchProfile(p.id)
                        dismiss()
                    } label: {
                        VStack(spacing: 8) {
                            ProfileAvatar(profile: p, size: 84)
                            Text(p.name).font(.ag(16, .semibold)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            Text("Always start as one of them on this device: Settings › Profiles.").font(.ag(13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .foregroundStyle(Theme.text)
    }
}
