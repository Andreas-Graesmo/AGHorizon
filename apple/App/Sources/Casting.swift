// Casting to a TV (#84). Chromecast and other Google Cast devices are found on the local network, and the app talks
// to them itself (AGHorizonKit's CastSender, as the desktop app does): the TV's own player opens the stream through
// the phone (CastRelay), which fetches it from the provider with the app's user agent. AirPlay comes from the
// system's own menu (the AirPlay button in the player); the player switches to the phone's own player for it
// (Player.swift), as VLC can send AirPlay only the sound.

import AGHorizonKit
import UIKit
import VLCKit

final class CastFinder {
    static let shared = CastFinder()

    /// The cast button's menu: the TVs found (with a moment to look, the first time), and this phone while casting
    func menu(current: CastDevice?, castable: Bool, pick: @escaping (CastDevice?) -> Void, done: @escaping ([UIMenuElement]) -> Void) {
        let b = CastBrowser.shared
        b.start()
        let waited = Date().timeIntervalSince(b.startedAt ?? Date())
        let wait = b.devices.isEmpty ? max(0, 2.5 - waited) : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            done(self?.elements(current: current, castable: castable, pick: pick) ?? [])
        }
    }

    private func elements(current: CastDevice?, castable: Bool, pick: @escaping (CastDevice?) -> Void) -> [UIMenuElement] {
        var out: [UIMenuElement] = []
        let tvs = CastBrowser.shared.devices
        for d in tvs {
            let on: UIMenuElement.State = current?.id == d.id ? .on : .off
            let action = UIAction(title: d.name, image: UIImage(systemName: "tv"),
                                  attributes: castable || on == .on ? [] : .disabled, state: on) { _ in
                if current?.id != d.id { pick(d) }
            }
            if !d.model.isEmpty { action.subtitle = d.model }
            out.append(action)
        }
        if tvs.isEmpty {
            let a = UIAction(title: "No Chromecast found", attributes: .disabled) { _ in }
            a.subtitle = "The TV must be on the same Wi-Fi, and AG Horizon allowed the local network (Settings › Privacy)"
            out.append(a)
        } else if !castable, current == nil {
            let a = UIAction(title: "This kind of stream can't be cast", attributes: .disabled) { _ in }
            out.append(a)
        }
        if current != nil {
            let back = UIAction(title: "This iPhone or iPad", image: UIImage(systemName: "iphone")) { _ in pick(nil) }
            out.append(UIMenu(title: "", options: .displayInline, children: [back]))
        }
        return [UIMenu(title: "Cast to", options: .displayInline, children: out)]
    }
}

/// VLC's questions and errors (VLCDialogProvider): questions are turned down (a casting one answered yes), and errors
/// go to the player's log. With nobody to answer, VLC would wait.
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
