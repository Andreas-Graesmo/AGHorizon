import AGHorizonKit
import SwiftUI

/// "My playlists" (index.html #switchDlg, ui.js openSwitcher): the top bar's playlist button opens it under the bar.
/// Find a playlist, pick it (its Live TV, Series or Movies), or Refresh, Edit or Remove it from its ⋯ menu.
struct SwitcherPopup: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router
    @AppStorage(ActivePlaylist.key) private var active = ""
    @State private var query = ""
    @State private var editing: Playlist?
    @State private var adding = false
    @State private var removing: Playlist?
    @FocusState private var typing: Bool

    private var shown: [Playlist] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.playlists.filter { q.isEmpty || $0.name.lowercased().contains(q) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // the dialog's backdrop: dim, a little blurred; a tap on it closes
            Rectangle().fill(.ultraThinMaterial).opacity(0.35)
                .background(Color(red: 4 / 255, green: 6 / 255, blue: 12 / 255).opacity(0.5))
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                head
                search
                Rectangle().fill(Theme.line).frame(height: 1)
                list
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack {
                    Spacer()
                    Button { close(); router.go(.playlists) } label: {
                        HStack(spacing: 6) { Text("All sources"); Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)) }
                            .font(.ag(13, .semibold)).foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
            }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .padding(.horizontal, 8).padding(.top, 50)
        }
        .sheet(item: $editing) { p in NavigationStack { PlaylistEditor(playlist: p) } }
        .sheet(isPresented: $adding) { NavigationStack { PlaylistEditor(playlist: nil) } }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove playlist", role: .destructive) {
                if let p = removing { model.remove(p) }
                removing = nil
            }
        }
    }

    private var head: some View {
        HStack(spacing: 8) {
            Text("My playlists").font(.ag(16, .strong)).foregroundStyle(Theme.text)
            CountPill(count: model.playlists.count)
            Spacer()
            Button { adding = true } label: { icon("plus") }.accessibilityLabel("Add playlist")
            Button { close(); router.go(.playlists) } label: { icon("arrow.up.right.square") }.accessibilityLabel("All sources")
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.top, 12).padding(.bottom, 8)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.muted)
            TextField("", text: $query, prompt: Text("Find a playlist…").foregroundColor(Theme.muted))
                .font(.ag(16)).foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($typing)
                .submitLabel(.go)
                .onSubmit { if let p = shown.first { pick(p) } }
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(typing ? Theme.accent : Theme.line, lineWidth: 1.5))
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 4) {
                if model.playlists.count > 1 && query.isEmpty {
                    row(name: "All playlists", sub: "\(model.playlists.count) playlists", icon: "square.stack.3d.up.fill", state: nil,
                        on: active.isEmpty || !model.playlists.contains { $0.id == active }) {
                        active = ""
                        close()
                    } menu: { EmptyView() }
                }
                ForEach(shown) { p in
                    row(name: p.name, sub: sub(p), icon: p.type.icon, state: model.status[p.id],
                        on: active == p.id || model.playlists.count == 1) {
                        pick(p)
                    } menu: {
                        Menu {
                            Button {
                                Task {
                                    await model.loadAll(force: true)
                                    await model.loadGuides(force: true)
                                }
                            } label: { Label("Refresh playlist", systemImage: "arrow.clockwise") }
                            Button { editing = p } label: { Label("Edit playlist", systemImage: "pencil") }
                            Divider()
                            Button(role: .destructive) { removing = p } label: { Label("Remove playlist", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted)
                                .frame(width: 30, height: 30)
                        }
                    }
                }
                if shown.isEmpty {
                    Text(model.playlists.isEmpty ? "No playlists yet" : "No playlists found")
                        .font(.ag(13)).foregroundStyle(Theme.muted).padding(.vertical, 18)
                }
            }
            .padding(10)
        }
        .frame(maxHeight: UIScreen.main.bounds.height * 0.46)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row<M: View>(name: String, sub: String, icon: String, state: LoadState?, on: Bool,
                                 action: @escaping () -> Void, @ViewBuilder menu: () -> M) -> some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Color(hex: "#8c99b4"))
                    .frame(width: 30, height: 30)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                if let state {
                    Circle().fill(dot(state)).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Theme.panel, lineWidth: 1.5)).offset(x: 2, y: 2)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.ag(14, .strong)).foregroundStyle(Theme.text).lineLimit(1)
                Text(sub).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if on {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            menu()
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 7)
        .background(on ? Theme.panel3 : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    private func sub(_ p: Playlist) -> String {
        var s = p.type.label
        if p.updated > 0 {
            s += " · updated " + Date(timeIntervalSince1970: p.updated / 1000).formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
        return s
    }

    /// a playlist picked: its lists (Live TV, unless you are on its Series or Movies)
    private func pick(_ p: Playlist) {
        active = p.id
        close()
        if ![AppTab.live, .series, .movies].contains(router.tab) { router.pick(.live) }
    }

    private func close() {
        typing = false
        withAnimation(.easeOut(duration: 0.15)) { router.switcherOpen = false }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).frame(width: 34, height: 34)
    }

    private func dot(_ s: LoadState) -> Color {
        switch s {
        case .ok: return Theme.green
        case .failed: return Theme.red
        case .loading: return Color(hex: "#f2b84b")
        }
    }
}
