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
                    Text(guideNote).foregroundStyle(.secondary)
                }
                ForEach(list, id: \.start) { p in
                    row(p, now: now).id(p.start)
                }
            }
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
                Text(clock(p.start)).font(.subheadline.monospacedDigit())
                    .foregroundStyle(live ? Theme.accent : Color.secondary)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.title).font(.subheadline.weight(live ? .semibold : .regular))
                        .foregroundStyle(past && !archived ? Color.secondary : Color.primary)
                    if live { ProgressLine(fraction: (now - p.start) / max(1, p.end - p.start)) }
                    if !p.desc.isEmpty { Text(p.desc).font(.caption).foregroundStyle(.secondary).lineLimit(live ? 4 : 2) }
                }
                Spacer(minLength: 0)
                if archived { Image(systemName: "arrow.counterclockwise.circle").foregroundStyle(Theme.accent) }
                if coming { Image(systemName: reminded ? "bell.fill" : "bell").foregroundStyle(reminded ? Theme.accent : Color.secondary) }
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

    private let perMinute: CGFloat = 4
    private let rowHeight: CGFloat = 58
    private let nameWidth: CGFloat = 110
    @State private var origin = GuideGridView.halfHour(Date().timeIntervalSince1970 * 1000 - 30 * 60_000)
    private let hours = 8.0

    static func halfHour(_ ms: Double) -> Double { (ms / 1_800_000).rounded(.down) * 1_800_000 }

    private var end: Double { origin + hours * 3_600_000 }
    private func x(_ ms: Double) -> CGFloat { CGFloat((ms - origin) / 60_000) * perMinute }

    var body: some View {
        let shown = channels.filter { model.programmes($0) != nil }
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                Section(header: timeline) {
                    ForEach(shown, id: \.uid) { ch in row(ch) }
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                EmptyNote(title: "No TV guide", text: "The guide hasn't loaded, or matches none of these channels.", icon: "list.bullet.rectangle")
            }
        }
        .navigationTitle("TV guide")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var timeline: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: nameWidth)
            ForEach(Array(stride(from: origin, to: end, by: 1_800_000)), id: \.self) { t in
                Text(clock(t)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 30 * perMinute, alignment: .leading)
            }
        }
        .frame(height: 26)
        .background(.bar)
    }

    private func row(_ ch: Item) -> some View {
        let list = (model.programmes(ch) ?? []).filter { $0.end > origin && $0.start < end }
        let now = Date().timeIntervalSince1970 * 1000
        return HStack(spacing: 0) {
            Button { player.play(ch, channels: channels) } label: {
                HStack(spacing: 6) {
                    Artwork(url: ch.logo, name: ch.name, ratio: 1, fit: true).frame(width: 30)
                    Text(ch.name).font(.caption2).lineLimit(2)
                }
                .frame(width: nameWidth - 8, alignment: .leading)
                .padding(.leading, 8)
            }
            .buttonStyle(.plain)
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: x(end), height: rowHeight)
                ForEach(list, id: \.start) { p in
                    let left = max(0, x(p.start)), right = min(x(end), x(p.end))
                    block(ch, p, now: now)
                        .frame(width: max(2, right - left - 2), height: rowHeight - 4)
                        .offset(x: left, y: 2)
                }
                // now
                Rectangle().fill(Theme.accent).frame(width: 2, height: rowHeight).offset(x: x(now))
            }
        }
        .frame(height: rowHeight)
    }

    private func block(_ ch: Item, _ p: Programme, now: Double) -> some View {
        let live = p.start <= now && now < p.end
        let archived = Xtream.canCatchUp(ch, p, now: now)
        let coming = p.start > now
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if reminded { Image(systemName: "bell.fill").font(.caption2).foregroundStyle(Theme.accent) }
                    Text(p.title).font(.caption.weight(live ? .semibold : .regular)).lineLimit(1)
                }
                Text("\(clock(p.start))–\(clock(p.end))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(live ? Theme.accent.opacity(0.25) : Color.white.opacity(p.end <= now ? 0.04 : 0.09)))
        }
        .buttonStyle(.plain)
        .disabled(!live && !archived && !coming)
    }
}
