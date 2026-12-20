// Casting to a TV (#84). Chromecast and other Google Cast devices are found by VLC (its renderer discovery, mDNS on
// the local network), and VLC sends the stream there itself, converting what the TV can't play. AirPlay comes from
// the system's own menu (the AirPlay button in the player); the player switches to the phone's own player for it
// (Player.swift), as VLC can send AirPlay only the sound.

import UIKit
import VLCKit

final class CastFinder: NSObject, VLCRendererDiscovererDelegate {
    static let shared = CastFinder()

    private var discoverers: [VLCRendererDiscoverer] = []
    private(set) var items: [VLCRendererItem] = []
    private var startedAt: Date?

    /// Starts looking the first time the menu opens (iOS then asks for the local network), and keeps looking
    func start() {
        guard startedAt == nil else { return }
        startedAt = Date()
        for d in VLCRendererDiscoverer.list() ?? [] {
            guard let r = VLCRendererDiscoverer(name: d.name) else { continue }
            r.delegate = self
            if r.start() { discoverers.append(r) }
        }
    }

    func rendererDiscovererItemAdded(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async {
            guard !self.items.contains(where: { $0 === item }) else { return }
            self.items.append(item)
        }
    }

    func rendererDiscovererItemDeleted(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async { self.items.removeAll { $0 === item } }
    }

    /// The cast button's menu: the TVs found (with a moment to look, the first time), and this phone while casting
    func menu(current: VLCRendererItem?, pick: @escaping (VLCRendererItem?) -> Void, done: @escaping ([UIMenuElement]) -> Void) {
        start()
        let waited = Date().timeIntervalSince(startedAt ?? Date())
        let wait = items.isEmpty ? max(0, 2.5 - waited) : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            var out: [UIMenuElement] = []
            let tvs = self.items.filter { $0.flags.rawValue & 2 != 0 || $0.flags.rawValue == 0 }   // plays video (VLCRendererPlaysVideo)
            for r in tvs.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                out.append(UIAction(title: r.name, image: UIImage(systemName: "tv"), state: current === r ? .on : .off) { _ in
                    if current !== r { pick(r) }
                })
            }
            if tvs.isEmpty {
                let a = UIAction(title: "No Chromecast found", attributes: .disabled) { _ in }
                a.subtitle = "The TV must be on the same Wi-Fi, and AG Horizon allowed the local network (Settings › Privacy)"
                out.append(a)
            }
            if current != nil {
                out.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: "This iPhone or iPad", image: UIImage(systemName: "iphone")) { _ in pick(nil) },
                ]))
            }
            done([UIMenu(title: "Cast to", options: .displayInline, children: out)])
        }
    }
}
