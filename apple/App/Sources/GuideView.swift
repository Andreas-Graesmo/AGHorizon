import AGHorizonKit
import SwiftUI

/// "19:30" or "7:30 PM", as the phone is set
func clock(_ ms: Double) -> String {
    Date(timeIntervalSince1970: ms / 1000).formatted(date: .omitted, time: .shortened)
}

/// One channel's programmes: what has been (from its archive, when it keeps one), what is on, and what is coming
struct ChannelGuideView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var reminders: Reminders
    @Environment(\.dismiss) private var dismiss
    var channel: Item

    var body: some View {
        let list = model.programmes(channel) ?? []
        let now = Date().timeIntervalSince1970 * 1000
        ScrollViewReader { proxy in
            List {
                if list.isEmpty {
                    Text(guideNote).foregroundStyle(Theme.muted).listRowBackground(Color.clear)
                }
                ForEach(list, id: \.start) { p in
                    row(p, now: now).id(p.start)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Theme.line)
                }
            }
            .agForm()
            .listStyle(.plain)
            .onAppear {
                if let cur = list.first(where: { $0.end > now }) { proxy.scrollTo(cur.start, anchor: .top) }
            }
        }
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { player.play(channel, channels: model.list(.live)) } label: { Image(systemName: "play.fill") }
            }
        }
        .task { await model.loadShortGuide(channel) }
    }

    private var guideNote: String {
        switch model.guideState[channel.pid] {
        case .loading?: return "The TV guide is loading…"
        case .failed(let m)?: return "No TV guide: \(m)"
        default: return "The TV guide has nothing for this channel."
        }
    }

    @ViewBuilder private func row(_ p: Programme, now: Double) -> some View {
        let live = p.start <= now && now < p.end
        let past = p.end <= now
        let archived = Xtream.canCatchUp(channel, p, now: now)
        let coming = p.start > now
        let reminded = reminders.has(Reminders.key(channel.uid, p.start))
        Button {
            if coming { reminders.toggle(reminders.programme(channel, p)); return }
            Task {
                if live {
                    player.play(channel, channels: model.list(.live))
                } else if archived, let it = await model.catchUp(channel, p) {
                    player.play(it)
                }
                if live || archived { dismiss() }
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(clock(p.start)).font(.ag(14).monospacedDigit())
                    .foregroundStyle(live ? Theme.accent : Theme.muted)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.title).font(.ag(14, live ? .semibold : .regular))
                        .foregroundStyle(past && !archived ? Theme.muted : Theme.text)
                    if live { ProgressLine(fraction: (now - p.start) / max(1, p.end - p.start)) }
                    if !p.desc.isEmpty { Text(p.desc).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(live ? 4 : 2) }
                }
                Spacer(minLength: 0)
                if archived { Image(systemName: "arrow.counterclockwise.circle").foregroundStyle(Theme.accent) }
                if coming { Image(systemName: reminded ? "bell.fill" : "bell").foregroundStyle(reminded ? Theme.accent : Theme.muted) }
            }
        }
        .buttonStyle(.plain)
        .disabled(!live && !archived && !coming)
    }
}

/// The TV guide: channels down, time across, from half an hour ago to the next hours. A programme on now plays its
/// channel; one from a channel's archive plays from the start.
struct GuideGridView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var reminders: Reminders
    @Environment(\.dismiss) private var dismiss
    var channels: [Item]
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false

    private let perMinute: CGFloat = 5
    private let rowHeight: CGFloat = 52
    private let nameWidth: CGFloat = 124
    @State private var origin = GuideGridView.halfHour(Date().timeIntervalSince1970 * 1000 - 30 * 60_000)
    @State private var category = ""
    @State private var scrollX: CGFloat = 0
    private let hours = 8.0

    static func halfHour(_ ms: Double) -> Double { (ms / 1_800_000).rounded(.down) * 1_800_000 }

    private var end: Double { origin + hours * 3_600_000 }
    private func x(_ ms: Double) -> CGFloat { CGFloat((ms - origin) / 60_000) * perMinute }
    /// the channel column stays at the left while the programmes scroll sideways
    private var stick: CGFloat { max(0, -scrollX) }

    var body: some View {
        let shown = channels.filter { model.programmes($0) != nil && (category.isEmpty || $0.group == category) }
        VStack(spacing: 0) {
            bar
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section(header: timeline) {
                        ForEach(shown, id: \.uid) { ch in row(ch) }
                    }
                }
                .background(GeometryReader { g in
                    Color.clear.preference(key: GuideScrollKey.self, value: g.frame(in: .named("guide")).minX)
                })
            }
            .coordinateSpace(name: "guide")
            .onPreferenceChange(GuideScrollKey.self) { scrollX = $0 }
            .overlay {
                if shown.isEmpty {
                    EmptyNote(title: "No TV guide", text: "The guide hasn't loaded, or matches none of these channels.", icon: "list.bullet.rectangle")
                }
            }
        }
        .agPage()
        .agTitle("TV guide", root: root)
    }

    /// .guide-bar: the category, and Earlier, Now and Later
    private var bar: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Category", selection: $category) {
                    Text("All channels").tag("")
                    ForEach(categories(channels), id: \.self) { Text($0).tag($0) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(category.isEmpty ? "All channels" : category).font(.ag(13)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10).frame(height: 31)
                .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
            }
            Spacer(minLength: 4)
            Button { origin -= 2 * 3_600_000 } label: { Text("‹ Earlier").font(.ag(13, .semibold)) }
                .buttonStyle(AGButtonStyle(kind: .ghost, compact: true))
            Button { origin = Self.halfHour(Date().timeIntervalSince1970 * 1000 - 30 * 60_000) } label: { Text("Now").font(.ag(13, .semibold)) }
                .buttonStyle(AGButtonStyle(kind: .accent, compact: true))
            Button { origin += 2 * 3_600_000 } label: { Text("Later ›").font(.ag(13, .semibold)) }
                .buttonStyle(AGButtonStyle(kind: .ghost, compact: true))
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(Theme.head)
    }

    private var timeline: some View {
        HStack(spacing: 0) {
            Text(Date(timeIntervalSince1970: origin / 1000).formatted(.dateTime.day().weekday(.abbreviated)))
                .font(.ag(12)).foregroundStyle(Theme.muted)
                .padding(.leading, 14)
                .frame(width: nameWidth, height: 34, alignment: .leading)
                .background(Theme.side)
                .offset(x: stick)
                .zIndex(1)
            ForEach(Array(stride(from: origin, to: end, by: 1_800_000)), id: \.self) { t in
                let midnight = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: t / 1000)) == 0
                    && Calendar.current.component(.minute, from: Date(timeIntervalSince1970: t / 1000)) == 0
                Text(midnight ? Date(timeIntervalSince1970: t / 1000).formatted(.dateTime.day().weekday(.abbreviated)) + " " + clock(t) : clock(t))
                    .font(.ag(12, midnight ? .strong : .regular).monospacedDigit())
                    .foregroundStyle(midnight ? Theme.text : Theme.muted)
                    .padding(.leading, 8)
                    .frame(width: 30 * perMinute, height: 34, alignment: .leading)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
            }
        }
        .background(Theme.side)
    }

    private func row(_ ch: Item) -> some View {
        let list = (model.programmes(ch) ?? []).filter { $0.end > origin && $0.start < end }
        let now = Date().timeIntervalSince1970 * 1000
        return HStack(spacing: 0) {
            Button { player.play(ch, channels: channels) } label: {
                HStack(spacing: 9) {
                    LogoBox(url: ch.logo, name: ch.name, size: 34)
                    Text(ch.name).font(.ag(12.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(width: nameWidth, height: rowHeight)
                .background(Theme.side)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
            .buttonStyle(.plain)
            .offset(x: stick)
            .zIndex(1)
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: x(end), height: rowHeight)
                ForEach(list, id: \.start) { p in
                    let left = max(0, x(p.start)), right = min(x(end), x(p.end))
                    block(ch, p, now: now)
                        .frame(width: max(2, right - left - 3), height: rowHeight - 9)
                        .offset(x: left, y: 4)
                }
                // now
                if now > origin && now < end {
                    Rectangle().fill(Theme.red).frame(width: 2, height: rowHeight).offset(x: x(now))
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.6)).frame(height: 1) }
        }
        .frame(height: rowHeight)
    }

    private func block(_ ch: Item, _ p: Programme, now: Double) -> some View {
        let live = p.start <= now && now < p.end
        let archived = Xtream.canCatchUp(ch, p, now: now)
        let coming = p.start > now
        let past = p.end <= now
        let reminded = reminders.has(Reminders.key(ch.uid, p.start))
        return Button {
            if coming { reminders.toggle(reminders.programme(ch, p)); return }
            Task {
                if live {
                    player.play(ch, channels: channels)
                } else if archived, let it = await model.catchUp(ch, p) {
                    player.play(it)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if reminded { Image(systemName: "bell.fill").font(.system(size: 9)).foregroundStyle(Theme.accent) }
                    if archived && !live { Image(systemName: "arrow.counterclockwise").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accent) }
                    Text(p.title).font(.ag(12, .strong)).foregroundStyle(past && !archived ? Theme.muted : Theme.text).lineLimit(1)
                }
                Text("\(clock(p.start))–\(clock(p.end))").font(.ag(11)).foregroundStyle(Theme.text.opacity(0.78)).lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(live ? Color(red: 0.31, green: 0.20, blue: 0.22) : Theme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(live ? Theme.accent : Theme.panel3, lineWidth: 1))
            .opacity(past && !archived ? 0.7 : 1)
        }
        .buttonStyle(.plain)
        .disabled(!live && !archived && !coming)
    }
}

private struct GuideScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
