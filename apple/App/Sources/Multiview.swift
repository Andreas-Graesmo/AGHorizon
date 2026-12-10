import AGHorizonKit
import AVFoundation
import SwiftUI
import VLCKit

/// Multi view (multiview.js): up to four live channels at once – side by side, stacked, three, or 2 × 2. Only one
/// picture plays sound: tap a picture to hear it. Each picture uses a provider connection of its own. Kept under
/// tuner.mv as the web app keeps it ({ layout, focus, slots: channel snapshots }).
struct MultiviewView: View {
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController

    enum Layout: String, CaseIterable {
        case side = "2c", stacked = "2r", bigLeft = "3c", bigTop = "3r", grid = "4"
        var count: Int { switch self { case .side, .stacked: return 2; case .bigLeft, .bigTop: return 3; case .grid: return 4 } }
        var label: String {
            switch self {
            case .side: return "Side by side"
            case .stacked: return "Stacked"
            case .bigLeft: return "3 · big left"
            case .bigTop: return "3 · big top"
            case .grid: return "2 × 2"
            }
        }
        var icon: String {
            switch self {
            case .side: return "rectangle.split.2x1"
            case .stacked: return "rectangle.split.1x2"
            case .bigLeft: return "rectangle.leadinghalf.inset.filled"
            case .bigTop: return "rectangle.tophalf.inset.filled"
            case .grid: return "square.grid.2x2"
            }
        }
    }

    @State private var layout = Layout.side
    @State private var focus = 0
    @State private var slots: [JSON?] = [nil, nil, nil, nil]
    @State private var picking: Int?
    @State private var loaded = false

    var body: some View {
        GeometryReader { g in
            let rects = frames(in: g.size)
            ZStack(alignment: .topLeading) {
                Color.black
                ForEach(0..<layout.count, id: \.self) { i in
                    tile(i)
                        .frame(width: rects[i].width - 2, height: rects[i].height - 2)
                        .offset(x: rects[i].minX + 1, y: rects[i].minY + 1)
                }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .agTitle("Multi view", root: root)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Layout", selection: $layout) {
                        ForEach(Layout.allCases, id: \.self) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    Button("Clear all", role: .destructive) { slots = [nil, nil, nil, nil]; save() }
                } label: { Image(systemName: layout.icon) }
            }
        }
        .sheet(item: Binding(get: { picking.map { Pick(i: $0) } }, set: { picking = $0?.i })) { p in
            ChannelPicker { ch in
                slots[p.i] = .object(AppModel.snap(ch))
                focus = p.i
                picking = nil
                save()
            }
        }
        .onAppear {
            // one thing at a time on the provider's connections: the single player stops
            player.stop()
            if !loaded {
                loaded = true
                let s = model.store.get("tuner.mv")
                layout = Layout(rawValue: s?["layout"]?.string ?? "") ?? .side
                focus = Int(s?["focus"]?.number ?? 0)
                let saved = s?["slots"]?.array ?? []
                slots = (0..<4).map { i in i < saved.count && saved[i] != .null ? saved[i] : nil }
            }
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onChange(of: layout) { _ in save() }
    }

    private struct Pick: Identifiable { var i: Int; var id: Int { i } }

    private func save() {
        model.store.set("tuner.mv", ["layout": .string(layout.rawValue), "focus": .number(Double(focus)),
                                     "slots": .array(slots.map { $0 ?? .null })])
    }

    @ViewBuilder private func tile(_ i: Int) -> some View {
        if let s = slots[i], let uid = s["uid"]?.string, let ch = model.item(uid), let p = model.playlist(ch.pid) {
            ZStack(alignment: .topLeading) {
                TilePlayer(item: ch, ua: p.ua, sound: focus == i)
                    .contentShape(Rectangle())
                    .onTapGesture { focus = i; save() }
                HStack(spacing: 6) {
                    Image(systemName: focus == i ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.ag(11))
                    Text(ch.name).font(.ag(11, .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Menu {
                        Button("Change channel") { picking = i }
                        Button("Remove", role: .destructive) { slots[i] = nil; save() }
                    } label: { Image(systemName: "ellipsis.circle.fill").font(.ag(14.5)) }
                }
                .padding(6)
                .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
            }
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(focus == i ? Theme.accent : .clear, lineWidth: 2))
        } else if let s = slots[i] {
            // a channel from a playlist that isn't loaded yet
            ZStack {
                Color.white.opacity(0.06)
                VStack(spacing: 6) {
                    ProgressView()
                    Text(s["name"]?.string ?? "").font(.ag(12)).foregroundStyle(Theme.muted)
                }
            }
            .onTapGesture { picking = i }
        } else {
            Button { picking = i } label: {
                ZStack {
                    Color.white.opacity(0.06)
                    Label("Add a channel", systemImage: "plus").font(.ag(13))
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// where each picture goes, in units of the layout (MV_UNITS)
    private func frames(in size: CGSize) -> [CGRect] {
        let w = size.width, h = size.height
        switch layout {
        case .side: return [CGRect(x: 0, y: 0, width: w / 2, height: h), CGRect(x: w / 2, y: 0, width: w / 2, height: h)]
        case .stacked: return [CGRect(x: 0, y: 0, width: w, height: h / 2), CGRect(x: 0, y: h / 2, width: w, height: h / 2)]
        case .bigLeft: return [CGRect(x: 0, y: 0, width: w * 2 / 3, height: h),
                               CGRect(x: w * 2 / 3, y: 0, width: w / 3, height: h / 2), CGRect(x: w * 2 / 3, y: h / 2, width: w / 3, height: h / 2)]
        case .bigTop: return [CGRect(x: 0, y: 0, width: w, height: h * 2 / 3),
                              CGRect(x: 0, y: h * 2 / 3, width: w / 2, height: h / 3), CGRect(x: w / 2, y: h * 2 / 3, width: w / 2, height: h / 3)]
        case .grid: return [CGRect(x: 0, y: 0, width: w / 2, height: h / 2), CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2),
                            CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2), CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2)]
        }
    }
}

/// one picture: a small VLC player of its own, without controls
struct TilePlayer: UIViewRepresentable {
    var item: Item
    var ua: String
    var sound: Bool

    final class Host: UIView {
        let player = VLCMediaPlayer()
        var uid = ""
        deinit { player.stop() }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.player.drawable = v
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        if v.uid != item.uid {
            v.uid = item.uid
            v.player.stop()
            if let u = URL(string: item.url), let m = VLCMedia(url: u) {
                if !ua.isEmpty { m.addOption(":http-user-agent=\(ua)") }
                m.addOption(":network-caching=3000")
                m.addOption(":http-reconnect")
                v.player.media = m
                v.player.play()
            }
        }
        v.player.audio?.isMuted = !sound
    }

    static func dismantleUIView(_ v: Host, coordinator: ()) {
        v.player.stop()
    }
}

/// a live channel to add: search the channels
struct ChannelPicker: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var picked: (Item) -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(model.shown(.live).filter { matches($0, query) }.prefix(300)), id: \.uid) { ch in
                    Button { picked(ch) } label: {
                        HStack(spacing: 10) {
                            Artwork(url: ch.logo, name: ch.name, ratio: 1, fit: true).frame(width: 36)
                            VStack(alignment: .leading) {
                                Text(ch.name).font(.ag(14))
                                if !ch.group.isEmpty { Text(ch.group).font(.ag(12)).foregroundStyle(Theme.muted) }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Theme.line)
                }
            }
            .agForm()
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search channels")
            .navigationTitle("Add a channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
