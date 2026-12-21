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
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            done(self?.elements(current: current, pick: pick) ?? [])
        }
    }

    private func elements(current: VLCRendererItem?, pick: @escaping (VLCRendererItem?) -> Void) -> [UIMenuElement] {
        var out: [UIMenuElement] = []
        let tvs = items.filter { r -> Bool in
            let flags = Int(r.flags)   // VLCRendererPlay comes through as a plain number
            return flags & 2 != 0 || flags == 0   // plays video (VLCRendererPlaysVideo)
        }
        let sorted = tvs.sorted { a, b in a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
        for r in sorted {
            let on: UIMenuElement.State = current === r ? .on : .off
            let action = UIAction(title: r.name, image: UIImage(systemName: "tv"), state: on) { _ in
                if current !== r { pick(r) }
            }
            out.append(action)
        }
        if sorted.isEmpty {
            let a = UIAction(title: "No Chromecast found", attributes: .disabled) { _ in }
            a.subtitle = "The TV must be on the same Wi-Fi, and AG Horizon allowed the local network (Settings › Privacy)"
            out.append(a)
        }
        if current != nil {
            let back = UIAction(title: "This iPhone or iPad", image: UIImage(systemName: "iphone")) { _ in pick(nil) }
            out.append(UIMenu(title: "", options: .displayInline, children: [back]))
        }
        return [UIMenu(title: "Cast to", options: .displayInline, children: out)]
    }
}

/// VLC's questions and errors (VLCDialogProvider). Casting to a Chromecast asks one before it converts a stream the
/// TV can't play ("Performance warning"): with nobody to answer it VLC waited, and the TV never started. That question
/// is answered yes here; other questions are turned down, and errors go to the player's note and log.
final class VLCDialogs: NSObject, VLCCustomDialogRendererProtocol {
    static let shared = VLCDialogs()
    private var provider: VLCDialogProvider?
    /// what VLC said, for the player: (text, is an error)
    var onMessage: ((String) -> Void)?

    /// once, before VLC plays (the shared library's dialogs)
    func install() {
        guard provider == nil else { return }
        provider = VLCDialogProvider(library: nil, customUI: true)
        provider?.customRenderer = self
    }

    func showError(withTitle error: String, message: String) {
        DispatchQueue.main.async { self.onMessage?("\(error): \(message)") }
    }

    func showLogin(withTitle title: String, message: String, defaultUsername username: String?, askingForStorage: Bool,
                   withReference reference: NSValue) {
        DispatchQueue.main.async {
            self.onMessage?("VLC asked to log in (\(title)): turned down")
            self.provider?.dismissDialog(withReference: reference)
        }
    }

    func showQuestion(withTitle title: String, message: String, type questionType: VLCDialogQuestionType,
                      cancel cancelString: String?, action1String: String?, action2String: String?,
                      withReference reference: NSValue) {
        DispatchQueue.main.async {
            // casting: "convert for the TV?" – yes (the first answer, "OK, don't warn me again", when there is one)
            let casting = "\(title) \(message)".range(of: #"chromecast|cast|convert|conversion|performance|transcod"#,
                                                         options: [.regularExpression, .caseInsensitive]) != nil
            if casting, action1String != nil || action2String != nil {
                self.onMessage?("VLC asked \"\(title)\": yes")
                self.provider?.postAction(action1String != nil ? 1 : 2, forDialogReference: reference)
            } else {
                self.onMessage?("VLC asked \"\(title)\": no")
                self.provider?.postAction(3, forDialogReference: reference)
            }
        }
    }

    func showProgress(withTitle title: String, message: String, isIndeterminate: Bool, position: Float,
                      cancel cancelString: String?, withReference reference: NSValue) {}

    func updateProgress(withReference reference: NSValue, message: String?, position: Float) {}

    func cancelDialog(withReference reference: NSValue) {}
}
