// The app's own player for films and episodes on iPhone and iPad: VLC's (MobileVLCKit), full screen over the page.
// It plays what the phone's own player can't: mkv, DTS and Dolby TrueHD sound, Blu-ray Dolby Vision, every
// subtitle format inside the file.
//
// The page talks to it as on Android TV (public/js/mobile.js, as tv.js does with PlayerController.kt):
//   page -> player  window.webkit.messageHandlers.aghPlayer.postMessage({ cmd: 'play' | 'stop', ... })
//   player -> page  window.iosNative({ token, type: 'time' | 'closed' | 'ended' | 'next' | 'picked' | 'error', ... })
// The Rust shell (src/lib.rs) hands the web view to AGHPlayer.attach(_:) once it is made.

import AVFoundation
import MediaPlayer
import MobileVLCKit
import UIKit
import WebKit

@objc(AGHPlayer)
final class AGHPlayer: NSObject, WKScriptMessageHandler {
    private static let shared = AGHPlayer()
    private weak var webView: WKWebView?
    private var screen: PlayerScreen?

    @objc static func attach(_ webView: WKWebView) {
        shared.webView = webView
        webView.configuration.userContentController.add(shared, name: "aghPlayer")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "play": play(body)
        case "stop": screen?.close(notify: false)
        default: break
        }
    }

    private func play(_ o: [String: Any]) {
        guard let s = o["url"] as? String, let url = URL(string: s) else { return }
        let item = PlayerItem(
            token: (o["token"] as? NSNumber)?.intValue ?? 0,
            url: url,
            ua: o["ua"] as? String ?? "",
            start: (o["start"] as? NSNumber)?.doubleValue ?? 0,
            title: o["title"] as? String ?? "",
            sub: o["sub"] as? String ?? "",
            audioLang: o["audioLang"] as? String ?? "",
            subLang: o["subLang"] as? String ?? "",
            subPicked: o["subPicked"] as? Bool ?? false,
            nextEp: o["nextEp"] as? String ?? "",
            accent: PlayerItem.color(o["accent"] as? String)
        )
        if let screen, screen.presentingViewController != nil {
            screen.load(item)   // the next episode: same screen, new video
            return
        }
        guard let web = webView, let top = Self.topController(from: web) else { return }
        let screen = PlayerScreen(item: item) { [weak self] event in self?.send(event) }
        screen.onGone = { [weak self, weak screen] in if self?.screen === screen { self?.screen = nil } }
        self.screen = screen
        top.present(screen, animated: true)
    }

    private static func topController(from view: UIView) -> UIViewController? {
        var c = view.window?.rootViewController
        while let p = c?.presentedViewController { c = p }
        return c
    }

    private func send(_ event: [String: Any]) {
        guard let web = webView,
              let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.iosNative && window.iosNative(\(json))", completionHandler: nil)
    }
}

struct PlayerItem {
    var token: Int
    var url: URL
    var ua: String
    var start: Double
    var title: String
    var sub: String
    var audioLang: String
    var subLang: String
    var subPicked: Bool
    var nextEp: String
    var accent: UIColor

    /// "#ff7a59" or "rgb(255, 122, 89)", as the page's --accent gives it
    static func color(_ s: String?) -> UIColor {
        let fallback = UIColor(red: 1, green: 0.48, blue: 0.35, alpha: 1)
        guard var s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return fallback }
        if s.hasPrefix("#") {
            s.removeFirst()
            if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
            guard s.count == 6, let v = UInt32(s, radix: 16) else { return fallback }
            return UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        let n = s.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap { Double($0) }
        guard n.count >= 3 else { return fallback }
        return UIColor(red: n[0] / 255, green: n[1] / 255, blue: n[2] / 255, alpha: 1)
    }

    /// The codes VLC is given for a language: the page's ("en", "no") and the three-letter ones files carry
    static func languages(_ code: String) -> String {
        let c = code.lowercased()
        guard !c.isEmpty else { return "" }
        let extra: [String: String] = [
            "no": "nor,nob,nno,nb,nn", "en": "eng", "sv": "swe", "da": "dan", "de": "ger,deu", "fr": "fre,fra",
            "es": "spa", "it": "ita", "nl": "dut,nld", "fi": "fin", "pl": "pol", "pt": "por", "ar": "ara", "tr": "tur",
            "ru": "rus", "ja": "jpn", "ko": "kor", "zh": "chi,zho", "hi": "hin", "el": "gre,ell", "he": "heb",
            "cs": "cze,ces", "hu": "hun", "ro": "rum,ron", "uk": "ukr", "fa": "per,fas", "is": "ice,isl",
        ]
        return extra[c].map { "\(c),\($0)" } ?? c
    }
}

final class PlayerScreen: UIViewController {
    private var item: PlayerItem
    private let emit: ([String: Any]) -> Void
    var onGone: (() -> Void)?

    private let player = VLCMediaPlayer()
    private let videoView = UIView()
    private let controls = UIView()
    private let shade = CAGradientLayer()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let tracksButton = UIButton(type: .system)
    private let fillButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let slider = UISlider()
    private let timeLabel = UILabel()
    private let leftLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let message = UILabel()

    private var ticker: Timer?
    private var hideAt = Date.distantFuture
    private var scrubbing = false
    private var lastReport = Date.distantPast
    private var started = false        // the first picture is there: the start position and tracks are set
    private var tracksSet = false
    private var finished = false
    private var filled = false
    private var wasPortrait = true

    init(item: PlayerItem, emit: @escaping ([String: Any]) -> Void) {
        self.item = item
        self.emit = emit
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override var prefersStatusBarHidden: Bool { controls.alpha < 0.5 }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    // MARK: building the screen

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = false
        pin(videoView, in: view)

        controls.backgroundColor = .clear
        pin(controls, in: view)
        shade.colors = [UIColor.black.withAlphaComponent(0.7).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.75).cgColor]
        shade.locations = [0, 0.28, 0.62, 1]
        controls.layer.addSublayer(shade)

        let tint = UIColor.white
        func symbol(_ b: UIButton, _ name: String, _ size: CGFloat, _ label: String) {
            b.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)), for: .normal)
            b.tintColor = tint
            b.accessibilityLabel = label
            b.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(b)
        }
        symbol(closeButton, "xmark", 20, "Close")
        symbol(tracksButton, "captions.bubble", 20, "Sound and subtitles")
        symbol(fillButton, "arrow.up.left.and.arrow.down.right", 18, "Fill the screen")
        symbol(backButton, "gobackward.10", 30, "Back 10 seconds")
        symbol(playButton, "pause.fill", 44, "Play or pause")
        symbol(forwardButton, "goforward.10", 30, "Forward 10 seconds")

        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        fillButton.addTarget(self, action: #selector(toggleFill), for: .touchUpInside)
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        tracksButton.showsMenuAsPrimaryAction = true
        tracksButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.trackMenu() ?? []) }])

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        subLabel.font = .systemFont(ofSize: 13)
        subLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        for l in [titleLabel, subLabel] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.lineBreakMode = .byTruncatingTail
            controls.addSubview(l)
        }
        for l in [timeLabel, leftLabel] {
            l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            l.textColor = .white
            l.text = "0:00"
            l.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(l)
        }
        slider.minimumTrackTintColor = item.accent
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.setThumbImage(Self.thumb(), for: .normal)
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.addTarget(self, action: #selector(scrubStart), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMove), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnd), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controls.addSubview(slider)

        nextButton.setTitle("Next episode", for: .normal)
        nextButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        nextButton.setTitleColor(.white, for: .normal)
        nextButton.backgroundColor = item.accent
        nextButton.layer.cornerRadius = 10
        nextButton.contentEdgeInsets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        nextButton.translatesAutoresizingMaskIntoConstraints = false
        nextButton.isHidden = true
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        view.addSubview(nextButton)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        message.textColor = .white
        message.font = .systemFont(ofSize: 15)
        message.numberOfLines = 0
        message.textAlignment = .center
        message.isHidden = true
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)

        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 12),
            closeButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            fillButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -12),
            fillButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            fillButton.widthAnchor.constraint(equalToConstant: 44),
            fillButton.heightAnchor.constraint(equalToConstant: 44),
            tracksButton.trailingAnchor.constraint(equalTo: fillButton.leadingAnchor, constant: -4),
            tracksButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            tracksButton.widthAnchor.constraint(equalToConstant: 44),
            tracksButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: tracksButton.leadingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: closeButton.topAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: tracksButton.leadingAnchor, constant: -8),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),

            playButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 80),
            playButton.heightAnchor.constraint(equalToConstant: 80),
            backButton.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -36),
            backButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 60),
            backButton.heightAnchor.constraint(equalToConstant: 60),
            forwardButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 36),
            forwardButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 60),
            forwardButton.heightAnchor.constraint(equalToConstant: 60),

            timeLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 20),
            timeLabel.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -14),
            timeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            leftLabel.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -20),
            leftLabel.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
            leftLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            slider.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: 10),
            slider.trailingAnchor.constraint(equalTo: leftLabel.leadingAnchor, constant: -10),
            slider.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),

            nextButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -20),
            nextButton.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -18),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: g.widthAnchor, constant: -48),
        ])
        leftLabel.textAlignment = .right

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        for r in [tap, double, pinch] as [UIGestureRecognizer] {
            r.delegate = self
            view.addGestureRecognizer(r)
        }

        player.drawable = videoView
        load(item)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        shade.frame = controls.bounds
        if filled { applyFill() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        // films are wide: turn to landscape, and back to how the phone was held when the player closes
        if let scene = view.window?.windowScene {
            wasPortrait = scene.interfaceOrientation.isPortrait
            if wasPortrait && UIDevice.current.userInterfaceIdiom == .phone {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
            }
        }
        remoteCommands(on: true)
    }

    private func pin(_ v: UIView, in parent: UIView) {
        v.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: parent.leadingAnchor), v.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            v.topAnchor.constraint(equalTo: parent.topAnchor), v.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    private static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 14, height: 14))
        }
    }

    // MARK: playing

    func load(_ next: PlayerItem) {
        item = next
        started = false
        tracksSet = false
        finished = false
        lastReport = .distantPast
        titleLabel.text = item.title
        subLabel.text = item.sub
        nextButton.isHidden = true
        message.isHidden = true
        spinner.startAnimating()
        slider.value = 0

        let media = VLCMedia(url: item.url)
        if !item.ua.isEmpty { media.addOption(":http-user-agent=\(item.ua)") }
        media.addOption(":network-caching=3000")
        media.addOption(":http-reconnect")
        if item.start > 1 { media.addOption(":start-time=\(Int(item.start))") }
        let audio = PlayerItem.languages(item.audioLang)
        if !audio.isEmpty { media.addOption(":audio-language=\(audio)") }
        let subs = PlayerItem.languages(item.subLang)
        if !subs.isEmpty { media.addOption(":sub-language=\(subs)") }
        player.media = media
        player.play()
        showControls()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        nowPlaying()
    }

    private var position: Double { Double(player.time.intValue) / 1000 }
    private var duration: Double { Double(player.media?.length.intValue ?? 0) / 1000 }

    private func tick() {
        let state = player.state
        let playing = player.isPlaying
        switch state {
        case .error:
            spinner.stopAnimating()
            if !finished {
                finished = true
                ticker?.invalidate()
                emit(["token": item.token, "type": "error", "message": "VLC could not play this video", "pos": position, "dur": duration])
            }
            return
        case .ended:
            guard !finished else { return }
            finished = true
            emit(["token": item.token, "type": "ended", "pos": duration, "dur": duration])
            return
        case .stopped where started:
            // the end of the file without an "ended" (VLC 3 says stopped then, on some files)
            guard !finished else { return }
            finished = true
            emit(["token": item.token, "type": "ended", "pos": duration, "dur": duration])
            return
        default: break
        }
        let t = position, d = duration
        if t > 0 || playing { started = started || t > 0 }
        if state == .buffering && !playing || !started { spinner.startAnimating() } else { spinner.stopAnimating() }
        if started && !tracksSet { pickSubtitles() }

        playButton.setImage(UIImage(systemName: playing || state == .opening || state == .buffering && !started ? "pause.fill" : "play.fill",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .semibold)), for: .normal)
        if !scrubbing && d > 0 {
            slider.value = Float(t / d)
            timeLabel.text = Self.clock(t)
            leftLabel.text = "-" + Self.clock(max(0, d - t))
        }
        // "Next episode" in the credits: the last 5 minutes, or the last tenth of a short episode (player.js nearEnd)
        let credits = !item.nextEp.isEmpty && d > 60 && d - t <= min(300, d * 0.1)
        if credits && nextButton.isHidden { nextButton.setTitle("Next episode · \(item.nextEp)", for: .normal) }
        nextButton.isHidden = !credits
        if playing && Date() > hideAt { hideControls() }
        if started && Date().timeIntervalSince(lastReport) >= 5 {
            lastReport = Date()
            emit(["token": item.token, "type": "time", "pos": t, "dur": d])
            nowPlaying()
        }
    }

    /// The subtitles the page wants (Settings › Languages, or picked for this title): VLC's sub-language did that.
    /// Without a wish only forced ones stay on: files mark full subtitles as default, and VLC turned those on.
    private func pickSubtitles() {
        let names = player.videoSubTitlesNames.compactMap { $0 as? String }
        let ids = player.videoSubTitlesIndexes.compactMap { ($0 as? NSNumber)?.int32Value }
        guard ids.count > 1 || Date().timeIntervalSince(lastReport) > 3 else { return }
        tracksSet = true
        guard item.subLang.isEmpty, player.currentVideoSubTitleIndex != -1 else { return }
        let cur = player.currentVideoSubTitleIndex
        if let i = ids.firstIndex(of: cur), i < names.count, names[i].lowercased().contains("forced") { return }
        player.currentVideoSubTitleIndex = -1
    }

    private func trackMenu() -> [UIMenuElement] {
        let lang = languages()
        func items(_ names: [Any], _ ids: [Any], _ cur: Int32, audio: Bool) -> [UIMenuElement] {
            let n = names.compactMap { $0 as? String }
            let ix = ids.compactMap { ($0 as? NSNumber)?.int32Value }
            return zip(n, ix).map { name, id in
                let label = id == -1 ? (audio ? "No sound" : "Off") : name
                return UIAction(title: label, state: id == cur ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    if audio { self.player.currentAudioTrackIndex = id } else { self.player.currentVideoSubTitleIndex = id }
                    let code = id == -1 ? "off" : (lang[id] ?? "")
                    if !(audio && id == -1) && !code.isEmpty {
                        self.emit(["token": self.item.token, "type": "picked", "audio": audio, "lang": code])
                    }
                    self.showControls()
                }
            }
        }
        let sound = items(player.audioTrackNames, player.audioTrackIndexes, player.currentAudioTrackIndex, audio: true).filter { ($0 as? UIAction)?.title != "No sound" }
        let subs = items(player.videoSubTitlesNames, player.videoSubTitlesIndexes, player.currentVideoSubTitleIndex, audio: false)
        return [
            UIMenu(title: "Sound", options: .displayInline, children: sound.isEmpty ? [UIAction(title: "No sound tracks", attributes: .disabled) { _ in }] : sound),
            UIMenu(title: "Subtitles", options: .displayInline, children: subs.isEmpty ? [UIAction(title: "No subtitles", attributes: .disabled) { _ in }] : subs),
        ]
    }

    /// track id -> its language code, from the file
    private func languages() -> [Int32: String] {
        var m: [Int32: String] = [:]
        for t in player.media?.tracksInformation ?? [] {
            guard let d = t as? [AnyHashable: Any], let id = (d["id"] as? NSNumber)?.int32Value,
                  let l = d["language"] as? String, !l.isEmpty else { continue }
            m[id] = l
        }
        return m
    }

    private static func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    private func seek(by s: Double) {
        let d = duration
        var t = position + s
        if d > 0 { t = min(t, d - 1) }
        player.time = VLCTime(int: Int32(max(0, t) * 1000))
        showControls()
    }

    // MARK: the controls

    @objc private func closeTapped() { close(notify: true) }
    @objc private func backTapped() { seek(by: -10) }
    @objc private func forwardTapped() { seek(by: 10) }
    @objc private func playTapped() { togglePlay() }
    @objc private func nextTapped() {
        nextButton.isHidden = true
        emit(["token": item.token, "type": "next", "pos": position, "dur": duration])
    }

    private func togglePlay() {
        if player.isPlaying { player.pause() } else { player.play() }
        showControls()
    }

    @objc private func scrubStart() { scrubbing = true; showControls() }
    @objc private func scrubMove() {
        let d = duration
        timeLabel.text = Self.clock(Double(slider.value) * d)
        leftLabel.text = "-" + Self.clock(max(0, d - Double(slider.value) * d))
        showControls()
    }
    @objc private func scrubEnd() {
        let d = duration
        if d > 0 { player.time = VLCTime(int: Int32(Double(slider.value) * d * 1000)) }
        scrubbing = false
        showControls()
    }

    @objc private func tapped() {
        if controls.alpha > 0.5 { hideControls() } else { showControls() }
    }

    /// a double tap on the left or right third: 10 seconds back or forward
    @objc private func doubleTapped(_ r: UITapGestureRecognizer) {
        let x = r.location(in: view).x, w = view.bounds.width
        if x < w / 3 { seek(by: -10) } else if x > w * 2 / 3 { seek(by: 10) } else { toggleFill() }
    }

    @objc private func pinched(_ r: UIPinchGestureRecognizer) {
        guard r.state == .ended else { return }
        if (r.scale > 1.05) != filled { toggleFill() }
    }

    @objc private func toggleFill() {
        filled.toggle()
        applyFill()
        fillButton.setImage(UIImage(systemName: filled ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        showControls()
    }

    /// the picture cut to the screen's shape (no black bars), or whole
    private var cropString: UnsafeMutablePointer<CChar>?
    private func applyFill() {
        let b = view.bounds
        let wanted: UnsafeMutablePointer<CChar>? = filled && b.height > 0 ? strdup("\(Int(b.width)):\(Int(b.height))") : nil
        player.videoCropGeometry = wanted
        if let old = cropString { free(old) }
        cropString = wanted
    }

    private func showControls() {
        UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
        hideAt = Date().addingTimeInterval(4)
        setNeedsStatusBarAppearanceUpdate()
    }

    private func hideControls() {
        guard !scrubbing else { return }
        UIView.animate(withDuration: 0.3) { self.controls.alpha = 0 }
        hideAt = .distantFuture
        setNeedsStatusBarAppearanceUpdate()
    }

    // MARK: the lock screen and Control Centre

    private var commandTargets: [Any] = []
    private func remoteCommands(on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        for t in commandTargets {
            c.playCommand.removeTarget(t); c.pauseCommand.removeTarget(t); c.togglePlayPauseCommand.removeTarget(t)
            c.skipForwardCommand.removeTarget(t); c.skipBackwardCommand.removeTarget(t); c.changePlaybackPositionCommand.removeTarget(t)
        }
        commandTargets = []
        guard on else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        commandTargets = [
            c.playCommand.addTarget { [weak self] _ in self?.player.play(); return .success },
            c.pauseCommand.addTarget { [weak self] _ in self?.player.pause(); return .success },
            c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success },
            c.skipForwardCommand.addTarget { [weak self] _ in self?.seek(by: 10); return .success },
            c.skipBackwardCommand.addTarget { [weak self] _ in self?.seek(by: -10); return .success },
            c.changePlaybackPositionCommand.addTarget { [weak self] e in
                guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                self.player.time = VLCTime(int: Int32(e.positionTime * 1000))
                return .success
            },
        ]
    }

    private func nowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.sub.isEmpty ? item.title : "\(item.title) · \(item.sub)",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? 1.0 : 0.0,
        ]
    }

    // MARK: closing

    /// notify: the person closed it (the page hears "closed"); not when the page asked for it
    func close(notify: Bool) {
        guard presentingViewController != nil, !isBeingDismissed else { return }
        let t = position, d = duration
        ticker?.invalidate()
        ticker = nil
        player.stop()
        remoteCommands(on: false)
        UIApplication.shared.isIdleTimerDisabled = false
        if notify { emit(["token": item.token, "type": "closed", "pos": t, "dur": d]) }
        let scene = view.window?.windowScene
        let back = wasPortrait && UIDevice.current.userInterfaceIdiom == .phone
        dismiss(animated: true) { [weak self] in
            if back { scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in } }
            self?.onGone?()
        }
    }

    deinit {
        if let c = cropString { free(c) }
    }
}

extension PlayerScreen: UIGestureRecognizerDelegate {
    /// taps on the buttons and the slider are theirs
    func gestureRecognizer(_ r: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let v = touch.view else { return true }
        return !(v is UIControl) && !(v.superview is UIControl)
    }
}
