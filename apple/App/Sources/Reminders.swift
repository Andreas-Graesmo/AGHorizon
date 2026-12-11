import AGHorizonKit
import SwiftUI
import UserNotifications

/// Reminders (reminders.js): "Remind me" on a programme that hasn't started, or on a match. A few minutes before it
/// starts (2 by default; set on the Reminders page), and if wanted again when it starts, the phone says so – a notification, also while the app is closed – and Watch plays the channel. Kept under
/// tuner.reminders (per profile) until the programme has ended.
@MainActor
final class Reminders: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    struct Reminder: Identifiable, Hashable {
        var key: String
        var title: String
        var start: Double      // ms since 1970
        var end: Double
        var ch: JSON?          // the channel's snapshot; none for a match without one
        var what: String       // "match" or ""
        var id: String { key }
    }

    static let leads = [2, 5, 10, 15]

    /// how many minutes before the start the notice comes (this device's setting)
    @Published var lead: Int = UserDefaults.standard.object(forKey: "agh.remindLead") as? Int ?? 2 {
        didSet { UserDefaults.standard.set(lead, forKey: "agh.remindLead"); save(); reschedule() }
    }
    /// a second notice when it starts
    @Published var atStart: Bool = UserDefaults.standard.bool(forKey: "agh.remindAtStart") {
        didSet { UserDefaults.standard.set(atStart, forKey: "agh.remindAtStart"); reschedule() }
    }
    private var ahead: Double { Double(lead) * 60_000 }

    private let model: AppModel
    @Published private(set) var list: [Reminder] = []
    @Published var notice: String?
    /// Watch on a notice: the channel to play (set by the app)
    var watch: ((Item) -> Void)?
    /// Watch on a match's notice without a channel: the Football page
    var openFootball: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init()
        UNUserNotificationCenter.current().delegate = self
        load()
    }

    static func key(_ id: String, _ start: Double) -> String { "\(id)|\(Int64(start))" }

    func has(_ key: String) -> Bool { list.contains { $0.key == key } }

    /// what this profile has, scheduled with the phone (another profile's are taken off)
    func load() {
        let now = AppModel.now
        list = (model.store.get("tuner.reminders")?.array ?? []).compactMap { j in
            guard let key = j["key"]?.string, let start = j["start"]?.number, let end = j["end"]?.number, end > now else { return nil }
            return Reminder(key: key, title: j["title"]?.string ?? "Untitled", start: start, end: end,
                            ch: j["ch"].flatMap { $0 == .null ? nil : $0 }, what: j["what"]?.string ?? "")
        }
        save()
        reschedule()
    }

    private func save() {
        model.store.set("tuner.reminders", .array(list.map { r -> JSON in
            ["key": .string(r.key), "title": .string(r.title), "start": .number(r.start), "end": .number(r.end),
             "ch": r.ch ?? .null, "what": .string(r.what), "fired": .bool(AppModel.now >= r.start - ahead)]
        }))
    }

    /// on or off; says which
    @discardableResult
    func toggle(_ r: Reminder) -> Bool {
        if has(r.key) {
            list.removeAll { $0.key == r.key }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [r.key, Self.startID(r.key)])
            save()
            notice = "Reminder removed: \(r.title)"
            return false
        }
        list.append(r)
        list.sort { $0.start < $1.start }
        save()
        let chName = r.ch?["name"]?.string.map { " on \($0)" } ?? ""
        notice = "We’ll remind you at \(clock(r.start - ahead)) · \(r.title)\(chName)"
        Task {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            if ok { schedule(r, late: true) } else { notice = "Notifications are off for AG Horizon: turn them on in the phone's Settings" }
        }
        return true
    }

    func programme(_ ch: Item, _ p: Programme) -> Reminder {
        Reminder(key: Self.key(ch.uid, p.start), title: p.title.isEmpty ? "Untitled" : p.title, start: p.start, end: p.end,
                 ch: .object(AppModel.snap(ch)), what: "")
    }

    func match(home: String, away: String, at: Double, channel: Item?) -> Reminder {
        let title = "\(home) – \(away)"
        return Reminder(key: Self.key("match:" + title, at), title: title, start: at, end: at + 2 * 3_600_000,
                        ch: channel.map { .object(AppModel.snap($0)) }, what: "match")
    }

    private static func startID(_ key: String) -> String { key + "|start" }

    /// the notice before the start (late: right away if that time has passed) and, if wanted, the one at the start
    private func schedule(_ r: Reminder, late: Bool = false) {
        let chName = r.ch?["name"]?.string.map { " on \($0)" } ?? ""
        let now = AppModel.now
        if late || r.start - ahead > now {
            notify(r, id: r.key, at: r.start - ahead, body: "Starts at \(clock(r.start))\(chName)")
        }
        if atStart, r.start > now + 1000 {
            notify(r, id: Self.startID(r.key), at: r.start, body: "Starting now\(chName)")
        }
    }

    private func notify(_ r: Reminder, id: String, at: Double, body: String) {
        let c = UNMutableNotificationContent()
        c.title = r.title
        c.body = body
        c.sound = .default
        c.userInfo = ["key": r.key]
        let fire = Date(timeIntervalSince1970: at / 1000)
        let trigger: UNNotificationTrigger = fire.timeIntervalSinceNow > 1
            ? UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire), repeats: false)
            : UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
    }

    private func reschedule() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        Task {
            let now = AppModel.now
            let s = await center.notificationSettings()
            guard s.authorizationStatus == .authorized else { return }
            for r in list where r.start > now { schedule(r) }
        }
    }

    // MARK: the notification

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let key = response.notification.request.content.userInfo["key"] as? String ?? ""
        await MainActor.run { self.open(key) }
    }

    private func open(_ key: String) {
        guard let r = list.first(where: { $0.key == key }) else { return }
        if let uid = r.ch?["uid"]?.string, let it = model.item(uid) {
            watch?(it)
        } else if r.what == "match" {
            openFootball?()
        }
    }
}

/// More › Reminders
struct RemindersView: View {
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false
    @EnvironmentObject private var reminders: Reminders

    var body: some View {
        List {
            Section {
                Picker("Notify me", selection: $reminders.lead) {
                    ForEach(Reminders.leads, id: \.self) { Text("\($0) minutes before").tag($0) }
                }
                .pickerStyle(.menu).tint(Theme.accent)
                Toggle("Again when it starts", isOn: $reminders.atStart).tint(Theme.accent)
            } footer: {
                Text("A notification on this phone, also while the app is closed.")
            }
            .listRowBackground(Theme.panel)
            Section {
                if reminders.list.isEmpty {
                    Text("No reminders. Tap a programme that hasn’t started in the TV guide, or a match on the Football page.")
                        .foregroundStyle(Theme.muted)
                }
                ForEach(reminders.list) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).font(.ag(14, .semibold))
                        let day = Date(timeIntervalSince1970: r.start / 1000).formatted(.dateTime.weekday(.wide).day().month())
                        Text("\(day) \(clock(r.start))\(r.ch?["name"]?.string.map { " · \($0)" } ?? "")")
                            .font(.ag(12)).foregroundStyle(Theme.muted)
                    }
                    .swipeActions { Button("Remove", role: .destructive) { reminders.toggle(r) } }
                }
            }
            .listRowBackground(Theme.panel)
        }
        .agForm()
        .agTitle("Reminders", root: root)
        .navigationBarTitleDisplayMode(.inline)
    }
}
