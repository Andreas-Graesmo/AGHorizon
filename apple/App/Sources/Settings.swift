import AGHorizonKit
import SwiftUI

/// The settings that are the web app's too, under its keys (per profile where it keeps them per profile): languages,
/// what was picked in the player for a title, and the categories hidden. None of them is synced.
extension AppModel {
    // MARK: languages

    /// the sound picked when a title has several (Settings › Languages): "" for the video's own default
    var audioLang: String {
        get { Languages.norm(store.get("tuner.audioLang")?.string ?? "") }
        set { store.set("tuner.audioLang", .string(newValue)); objectWillChange.send() }
    }

    /// subtitles turned on by themselves in this language: "" for off
    var subLang: String {
        get { Languages.norm(store.get("tuner.subLang")?.string ?? "") }
        set { store.set("tuner.subLang", .string(newValue)); objectWillChange.send() }
    }

    /// OpenSubtitles: the languages to look for (in order) and the account's name; the password is in the keychain
    private var subCfg: [String: JSON] { store.get("tuner.subs")?.object ?? [:] }
    private func setSubCfg(_ k: String, _ v: String) {
        var c = subCfg
        c[k] = .string(v)
        c["password"] = nil   // never here: the keychain keeps it
        store.set("tuner.subs", .object(c))
        objectWillChange.send()
    }

    var subSearchLangs: String {
        get { subCfg["langs"]?.string ?? "" }
        set { setSubCfg("langs", newValue) }
    }
    var subSearchList: [String] {
        subSearchLangs.split(whereSeparator: { " ,;".contains($0) }).map { Languages.norm(String($0)) }.filter { !$0.isEmpty }
    }
    var osUser: String {
        get { subCfg["username"]?.string ?? "" }
        set { setSubCfg("username", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    var osPassword: String {
        get { store.secret("opensubtitles-password") ?? "" }
        set { store.setSecret("opensubtitles-password", newValue.isEmpty ? nil : newValue); objectWillChange.send() }
    }

    /// what was picked in the player for a series, movie or channel (audio.js audKey, subtitles.js subPickKey)
    private static func pickKey(_ it: Item) -> String { it.kind == .episode && !it.seriesUid.isEmpty ? it.seriesUid : it.uid }

    func picked(_ it: Item, audio: Bool) -> String {
        store.get(audio ? "tuner.audioPick" : "tuner.subPick")?[Self.pickKey(it)]?.string ?? ""
    }

    func remember(_ it: Item, audio: Bool, lang: String) {
        let k = audio ? "tuner.audioPick" : "tuner.subPick"
        var m = store.get(k)?.object ?? [:]
        m[Self.pickKey(it)] = .string(lang == "off" ? "off" : (Languages.norm(lang).isEmpty ? lang : Languages.norm(lang)))
        if m.count > 400 { for x in m.keys.sorted().prefix(m.count - 400) { m[x] = nil } }
        store.set(k, .object(m))
    }

    /// the sound to pick for this title
    func audioFor(_ it: Item) -> String {
        let p = picked(it, audio: true)
        return p.isEmpty ? audioLang : p
    }

    /// the subtitles to turn on for this title: films and episodes only
    func subsFor(_ it: Item) -> String {
        guard it.isVod else { return "" }
        let p = picked(it, audio: false)
        return p == "off" ? "" : p.isEmpty ? subLang : p
    }

    // MARK: how subtitles look (tuner.subLook, as the web app keeps it)

    static let subSizes: [(key: String, label: String, scale: Float)] = [("s", "Small", 0.75), ("m", "Medium", 1), ("l", "Large", 1.3), ("xl", "Extra large", 1.6)]
    static let subColors: [(hex: String, label: String)] = [("#ffffff", "White"), ("#ffe14d", "Yellow"), ("#6fe3ff", "Cyan"), ("#7dff8a", "Green")]

    var subLook: [String: JSON] { store.get("tuner.subLook")?.object ?? [:] }
    var subSize: String {
        get { subLook["size"]?.string ?? "m" }
        set { setLook("size", newValue) }
    }
    var subColor: String {
        get { subLook["color"]?.string ?? "#ffffff" }
        set { setLook("color", newValue) }
    }
    var subBold: Bool {
        get { subLook["bold"] == .bool(true) }
        set { var l = subLook; l["bold"] = .bool(newValue); store.set("tuner.subLook", .object(l)); applyLook() }
    }
    private func setLook(_ k: String, _ v: String) {
        var l = subLook
        l[k] = .string(v)
        store.set("tuner.subLook", .object(l))
        applyLook()
    }

    /// the player follows the settings: at once for what plays, and for what plays next
    func applyLook() {
        PlayerEngine.subtitleScale = Self.subSizes.first { $0.key == subSize }?.scale ?? 1
        PlayerEngine.subtitleColor = Int(subColor.dropFirst(), radix: 16) ?? 0xFFFFFF
        PlayerEngine.subtitleBold = subBold
        objectWillChange.send()
        lookChanged?()
    }

    // MARK: hidden categories

    /// "pid:mode" -> the categories hidden there: what's in them is left out everywhere
    var hiddenCats: [String: Set<String>] {
        (store.get("tuner.hiddenCats")?.object ?? [:]).mapValues { Set(($0.array ?? []).compactMap(\.string)) }
    }

    func setHidden(_ pid: String, _ mode: Mode, _ groups: Set<String>) {
        var all = store.get("tuner.hiddenCats")?.object ?? [:]
        all["\(pid):\(mode.rawValue)"] = groups.isEmpty ? nil : .array(groups.sorted().map(JSON.string))
        store.set("tuner.hiddenCats", .object(all))
        objectWillChange.send()
    }

    /// a section's items without the hidden categories
    func shown(_ mode: Mode) -> [Item] {
        let h = hiddenCats
        let all = list(mode)
        guard !h.isEmpty else { return all }
        return all.filter { it in !(h["\(it.pid):\(mode.rawValue)"]?.contains(it.group) ?? false) }
    }
}

/// More › Languages and subtitles
struct LanguagesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var checking = false
    @State private var account = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SetCard {
                    SetRow(title: "Preferred audio language",
                           sub: "When a movie, episode or channel has several audio tracks, this language is picked. What you pick in the player is remembered for that series, movie or channel.",
                           first: true) {
                        languagePicker(off: "The video’s own default", value: Binding(get: { model.audioLang }, set: { model.audioLang = $0 }))
                    }
                    SetRow(title: "Turn on subtitles automatically",
                           sub: "When a movie or episode has subtitles in this language, they go on by themselves. What you pick in the player is remembered for that series or movie.") {
                        languagePicker(off: "Off", value: Binding(get: { model.subLang }, set: { model.subLang = $0 }))
                    }
                    SetRow(title: "Subtitle size",
                           sub: "For the subtitles in the video, OpenSubtitles’ and those saved with a download. Colour and background stay VLC’s own: this VLC has no setting for them.") {
                        Seg(options: AppModel.subSizes.map { ($0.key, $0.label) },
                            value: Binding(get: { model.subSize }, set: { model.subSize = $0 }))
                    }
                }
                SetCard {
                    SetRow(title: "OpenSubtitles",
                           sub: PlayerController.openSubtitles.available
                               ? "Subtitles from opensubtitles.com in the player’s subtitles menu, in these languages. A free account there gives 5 downloads a day. The password stays on this device."
                               : "OpenSubtitles isn’t available in this build of the app.",
                           first: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Languages, e.g. no, en", text: Binding(get: { model.subSearchLangs }, set: { model.subSearchLangs = $0 }))
                                .textInputAutocapitalization(.never).autocorrectionDisabled().font(.ag(16)).agInput()
                            TextField("Username", text: Binding(get: { model.osUser }, set: { model.osUser = $0 }))
                                .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).font(.ag(16)).agInput()
                            SecureField("Password", text: Binding(get: { model.osPassword }, set: { model.osPassword = $0 }))
                                .textContentType(.password).font(.ag(16)).agInput()
                            HStack(spacing: 10) {
                                Button(checking ? "Logging in…" : "Check the account") { Task { await check() } }
                                    .buttonStyle(.agGhost)
                                    .disabled(checking || model.osUser.isEmpty || model.osPassword.isEmpty)
                                if !account.isEmpty { Text(account).font(.ag(13)).foregroundStyle(Theme.muted) }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func languagePicker(off: String, value: Binding<String>) -> some View {
        SelectBox(value: value.wrappedValue.isEmpty ? off : Languages.name(value.wrappedValue)) {
            Picker("", selection: value) {
                Text(off).tag("")
                ForEach(Languages.choices.sorted { Languages.name($0) < Languages.name($1) }, id: \.self) { Text(Languages.name($0)).tag($0) }
            }
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            let r = try await PlayerController.openSubtitles.login(user: model.osUser, pass: model.osPassword)
            account = r.remaining.map { "Logged in · \($0) downloads left today" } ?? "Logged in"
        } catch {
            account = error.localizedDescription
        }
    }
}

/// More › Hidden categories: per playlist and section; what's in them is left out of the lists, search and Home
struct HiddenCategoriesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            if model.playlists.isEmpty { Text("No playlists").foregroundStyle(Theme.muted) }
            ForEach(model.playlists) { p in
                Section(p.name) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        let groups = categories(model.list(m).filter { $0.pid == p.id })
                        if !groups.isEmpty {
                            NavigationLink {
                                CategoryToggles(pid: p.id, mode: m, groups: groups)
                            } label: {
                                HStack {
                                    Text(m == .live ? "Live TV" : m == .movie ? "Movies" : "Series")
                                    Spacer()
                                    let n = model.hiddenCats["\(p.id):\(m.rawValue)"]?.count ?? 0
                                    Text(n == 0 ? "All shown" : "\(n) hidden").foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Theme.panel)
            }
        }
        .agForm()
    }
}

private struct CategoryToggles: View {
    @EnvironmentObject private var model: AppModel
    var pid: String
    var mode: Mode
    var groups: [String]

    var body: some View {
        let hidden = model.hiddenCats["\(pid):\(mode.rawValue)"] ?? []
        List {
            Section {
                Button("Show all") { model.setHidden(pid, mode, []) }.disabled(hidden.isEmpty)
                Button("Hide all") { model.setHidden(pid, mode, Set(groups)) }
            }
            .listRowBackground(Theme.panel)
            Section {
                ForEach(groups, id: \.self) { g in
                    Toggle(g.isEmpty ? "No category" : g, isOn: Binding(
                        get: { !hidden.contains(g) },
                        set: { on in
                            var h = model.hiddenCats["\(pid):\(mode.rawValue)"] ?? []
                            if on { h.remove(g) } else { h.insert(g) }
                            model.setHidden(pid, mode, h)
                        }))
                }
            } footer: {
                Text("Turned off: left out of the lists, search, Home and Football.")
            }
            .listRowBackground(Theme.panel)
        }
        .agForm()
        .navigationTitle(mode == .live ? "Live TV" : mode == .movie ? "Movies" : "Series")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// More › Player
struct PlayerSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("agh.softwareDecoding") private var software = false

    var body: some View {
        ScrollView {
            SetCard {
                SetToggle(title: "Play next episode automatically", first: true,
                          isOn: Binding(get: { model.autonext }, set: { model.autonext = $0 }))
                SetRow(title: "Decoding",
                       sub: "The phone's chip is faster and easier on the battery. VLC's own decoder is a way round pictures the chip gets wrong. Also in the player's ••• menu.") {
                    Seg(options: [(false, "The phone's chip"), (true, "VLC's own")], value: $software)
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 30)
        }
    }
}

extension Color {
    /// "#ff7a59"
    init(hex: String) {
        let v = Int(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
}
