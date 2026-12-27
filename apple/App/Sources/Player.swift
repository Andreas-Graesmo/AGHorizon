// The app's own player: VLC's (VLCKit 4). It plays what the phone's player can't (mkv, DTS and Dolby TrueHD sound,
// Blu-ray Dolby Vision, the subtitles inside the file), in the page's player box (on a title's page, or small in a
// corner while browsing), full screen, and in Picture in Picture.
//
// Two parts:
//   PlayerEngine  VLC, Picture in Picture, the lock screen's controls
//   PlayerView    the picture with its own controls, docked, mini or full screen
// PlayerController (PlayerController.swift) says what to play and where, and hears back from it through onEvent:
//   { token, type: 'time' | 'closed' | 'ended' | 'next' | 'picked' | 'expand' | 'error', ... }

import AGHorizonKit
import AVFoundation
import AVKit
import CoreMedia
import MediaPlayer
import ObjectiveC
import UIKit
import VLCKit

// MARK: - what to play

struct PlayerItem {
    var token: Int
    var url: URL
    var ua: String
    var start: Double
    var title: String
    var sub: String
    var audioLang: String
    var subLang: String
    var nextEp: String
    var accent: UIColor
    var live: Bool   // a live channel: no seeking, no end
    /// VLC options for this one (":sub-autodetect-file=0" for a download whose subtitles the app adds itself)
    var options: [String] = []
    /// subtitle files to add (a download's saved .srt files); the first with `on` is turned on
    var subFiles: [(url: URL, on: Bool)] = []
    /// the same stream as the phone's own player can open it (HLS, MP4), for AirPlay with the picture; nil when it
    /// can't (then AirPlay carries the sound only)
    var airplay: URL? = nil
    /// the provider's own address (http), when it isn't what plays on the phone (a live channel through the app)
    var source: URL? = nil

    /// What a Chromecast plays (#84), fetching it through the phone: the stream the phone's own player could open
    /// (HLS, MP4), or a film's file (MKV, which newer Chromecasts and Google TVs play). nil: nothing it can play.
    /// a Matroska film from the provider, which the phone repackages for an Apple TV (AirPlay with the picture)
    var airplayFilm: URL? {
        guard airplay == nil, let s = source, s.scheme?.lowercased().hasPrefix("http") == true,
              s.pathExtension.lowercased() == "mkv" else { return nil }
        return s
    }

    var cast: (url: URL, type: String)? {
        for u in [airplay, source].compactMap({ $0 }) where u.scheme?.lowercased().hasPrefix("http") == true {
            if let t = CastSession.contentType(u) { return (u, t) }
        }
        return nil
    }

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

/// a capsule whose round ends follow its height, whenever that changes (leaving full screen made it smaller after
/// its corners had been set)
final class Capsule: UIVisualEffectView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// The phone's video chip hands VLC pictures taller than the film (rows of padding under it, as its decoder works in
/// blocks), and VLC's Picture in Picture capable output gives them to iOS without saying which part is the picture,
/// so the padding showed as a green bar along the bottom. Each picture on its way to iOS's display layer gets that
/// said (its clean aperture): the film's own size, from its top left corner. VLC's own decoder makes pictures of the
/// film's size, which are left as they are.
enum CleanAperture {
    private static let lock = NSLock()
    private static var size = CGSize.zero

    /// the film's picture size, as VLC knows it; zero while it doesn't
    static var visible: CGSize {
        get { lock.lock(); defer { lock.unlock() }; return size }
        set { lock.lock(); size = newValue; lock.unlock() }
    }

    private typealias Enqueue = @convention(c) (AnyObject, Selector, CMSampleBuffer) -> Void

    /// once, before VLC draws: AVSampleBufferDisplayLayer's enqueueSampleBuffer: trims what it is given first
    static let install: Void = {
        let sel = NSSelectorFromString("enqueueSampleBuffer:")
        guard let method = class_getInstanceMethod(AVSampleBufferDisplayLayer.self, sel) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Enqueue.self)
        let trimming: @convention(block) (AnyObject, CMSampleBuffer) -> Void = { layer, sample in
            original(layer, sel, trimmed(sample) ?? sample)
        }
        method_setImplementation(method, imp_implementationWithBlock(trimming))
    }()

    /// the same picture, told which part of it is the film; nil when there is nothing to trim
    private static func trimmed(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return nil }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        let film = visible
        let fw = Int(film.width), fh = Int(film.height)
        guard fw > 0, fh > 0, fw <= w, fh <= h, fw < w || fh < h else { return nil }
        // the aperture's centre, from the picture's centre: the film sits in the top left corner
        let aperture: [CFString: Any] = [
            kCVImageBufferCleanApertureWidthKey: fw,
            kCVImageBufferCleanApertureHeightKey: fh,
            kCVImageBufferCleanApertureHorizontalOffsetKey: Double(fw - w) / 2,
            kCVImageBufferCleanApertureVerticalOffsetKey: Double(fh - h) / 2,
        ]
        CVBufferSetAttachment(pixels, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels,
                                                           formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }
}

// MARK: - the engine: VLC and Picture in Picture

/// What VLC draws into, and what Picture in Picture asks about the playback (VLCDrawable.h). VLC may ask from its
/// own threads, so the size is kept here rather than read from the view.
final class VideoDrawable: NSObject, VLCDrawable, VLCPictureInPictureDrawable, VLCPictureInPictureMediaControlling {
    weak var view: UIView?
    weak var engine: PlayerEngine?
    private let lock = NSLock()
    private var size = CGRect(x: 0, y: 0, width: 16, height: 9)

    func update(_ bounds: CGRect) {
        lock.lock(); size = bounds; lock.unlock()
    }

    func addSubview(_ v: UIView!) {
        guard let v else { return }
        let add = { [weak self] in
            guard let host = self?.view else { return }
            v.frame = host.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(v)
            self?.engine?.note("VLC: a picture view (\(host.subviews.count) in all)")
        }
        if Thread.isMainThread { add() } else { DispatchQueue.main.async(execute: add) }
    }

    func bounds() -> CGRect {
        lock.lock(); defer { lock.unlock() }
        return size
    }

    func mediaController() -> VLCPictureInPictureMediaControlling! { self }

    func pictureInPictureReady() -> ((VLCPictureInPictureWindowControlling?) -> Void)! {
        { [weak self] controller in
            DispatchQueue.main.async { self?.engine?.pipReady(controller) }
        }
    }

    // Picture in Picture's own buttons
    func play() { onMain { self.engine?.play() } }
    func pause() { onMain { self.engine?.pausedByPip = Date(); self.engine?.note("PiP asked to pause"); self.engine?.pause() } }
    private func onMain(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }
    func seek(by offset: Int64, completion: (() -> Void)!) {
        DispatchQueue.main.async {
            self.engine?.seek(by: Double(offset) / 1000)
            completion?()
        }
    }
    /// live TV: a minute past where it is, as a length; with none, Picture in Picture takes it for endless live and
    /// shows a stop button instead of pause (the engine renews it while Picture in Picture is on)
    func mediaLength() -> Int64 {
        guard let engine else { return 0 }
        if engine.live { return Int64(engine.position * 1000) + 60_000 }
        return Int64(engine.duration * 1000)
    }
    func mediaTime() -> Int64 { Int64((engine?.position ?? 0) * 1000) }
    func isMediaSeekable() -> Bool { !(engine?.live ?? true) && (engine?.player.isSeekable ?? false) }
    func isMediaPlaying() -> Bool { engine?.playing ?? false }
}

final class PlayerEngine: NSObject, VLCMediaPlayerDelegate {
    let player = VLCMediaPlayer()
    let drawable = VideoDrawable()
    private(set) var pip: VLCPictureInPictureWindowControlling?
    private(set) var inPip = false
    /// when Picture in Picture's own button last paused: going back to the app pauses too, and that is undone
    var pausedByPip = Date.distantPast
    private var pipClock: Timer?
    var onPip: ((_ available: Bool, _ active: Bool) -> Void)?
    var onState: (() -> Void)?
    /// Playing or paused as last asked, then as VLC says: VLC's own isPlaying follows a moment later, and Picture in
    /// Picture's button showed the old state from it
    private(set) var playing = false
    private(set) var live = false
    /// Casting (#84): the Chromecast playing the stream, fetching it through the phone (CastRelay); VLC stands
    /// still meanwhile, and the controls work the TV. nil: playing on the phone.
    private(set) var cast: CastSession?
    /// what is being cast, from where: the film's length here, as a TV may not know it
    private var castDuration = 0.0
    /// the TV said something (where it is, playing or paused), or casting ended there: (ended, why)
    var onCast: ((_ ended: Bool, _ why: String?) -> Void)?
    /// AirPlay with the picture: VLC can't send video there, so the phone's own player plays the same stream and iOS
    /// sends it to the Apple TV; nil otherwise
    private(set) var airplay: AVPlayer?
    let airplayLayer = AVPlayerLayer()
    private var airplayWatch: NSKeyValueObservation?
    private var externalWatch: NSKeyValueObservation?
    /// the phone's player went to the TV, and later came back from it (AirPlay turned off)
    var onAirPlayExternal: ((Bool) -> Void)?
    /// the phone's player couldn't open the stream: VLC took over again, and AirPlay carries the sound only
    var onAirPlayFailed: (() -> Void)?

    init(surface: UIView) {
        _ = CleanAperture.install
        VLCDialogs.shared.install()
        super.init()
        drawable.view = surface
        drawable.engine = self
        player.drawable = drawable
        player.delegate = self
    }

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async {
            let name: String
            switch newState {
            case .nothingSpecial: name = "idle"
            case .opening: name = "opening"
            case .playing: name = self.player.canPause ? "playing, can pause" : "playing, can't pause"
            case .paused: name = "paused"
            case .stopped: name = "stopped"
            case .stopping: name = "stopping"
            case .error: name = "error"
            @unknown default: name = "state \(newState.rawValue)"
            }
            self.note("VLC: " + name)
            switch newState {
            case .playing: self.playing = true
            case .paused, .stopped, .error: self.playing = false
            default: break
            }
            self.pip?.invalidatePlaybackState()
            self.onState?()
        }
    }

    /// VLC's own word on whether it is waiting for data: below 1 while it fills its buffer
    var buffering = true
    func mediaPlayerBufferingChanged(_ progress: Float) {
        DispatchQueue.main.async {
            if (progress < 1) != self.buffering { self.note(progress < 1 ? "VLC: buffering" : "VLC: buffered") }
            self.buffering = progress < 1
        }
    }

    // video tracks coming and going: a new one means a new picture output, and a new Picture in Picture
    func mediaPlayerTrackAdded(_ id: String, with type: VLCMedia.TrackType) {
        guard type == .video else { return }
        DispatchQueue.main.async { self.note("VLC: video track \(id) added") }
    }
    func mediaPlayerTrackRemoved(_ id: String, with type: VLCMedia.TrackType) {
        guard type == .video else { return }
        DispatchQueue.main.async { self.note("VLC: video track \(id) removed") }
    }

    /// What happened, newest last: More › What happened shows it, to tell what went wrong where nothing else does
    private(set) var log: [String] = []
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    func note(_ s: String) {
        log.append("\(Self.clock.string(from: Date()))  \(s)")
        if log.count > 40 { log.removeFirst(log.count - 40) }
    }

    func play() {
        if let c = cast {
            note("play (cast)")
            playing = true
            c.play()
            onState?()
            return
        }
        if let a = airplay {
            note("play (AirPlay)")
            playing = true
            a.play()
            onState?()
            return
        }
        if live, let item = current, [.stopped, .error, .nothingSpecial].contains(player.state) {
            note("play: the stream had stopped, connecting again")
            load(item)   // a live stream that ended while paused: from where it is now
            return
        }
        if !live, let item = current, [.stopped, .nothingSpecial].contains(player.state), player.media == nil {
            load(item)
            return
        }
        note("play")
        playing = true
        player.play()
        pip?.invalidatePlaybackState()
        onState?()
    }

    func pause() {
        if let c = cast {
            note("pause (cast)")
            playing = false
            c.pause()
            onState?()
            return
        }
        if let a = airplay {
            note("pause (AirPlay)")
            playing = false
            a.pause()
            onState?()
            return
        }
        note(player.canPause ? "pause" : "pause (VLC says it can't)")
        playing = false
        player.pause()
        pip?.invalidatePlaybackState()
        onState?()
    }

    var position: Double {
        if let c = cast { return max(0, c.status.now) }
        if let a = airplay {
            let t = CMTimeGetSeconds(a.currentTime())
            return t.isFinite ? max(0, t) : 0
        }
        return Double(player.time.value?.int64Value ?? 0) / 1000
    }
    var duration: Double {
        if let c = cast { return c.status.duration > 0 ? c.status.duration : castDuration }
        if let a = airplay {
            let d = a.currentItem.map { CMTimeGetSeconds($0.duration) } ?? 0
            return d.isFinite ? max(0, d) : 0
        }
        return Double(player.media?.length.value?.int64Value ?? 0) / 1000
    }

    func load(_ item: PlayerItem, autoplay: Bool = true) {
        if current?.url != item.url { addedSubs = [] }
        if airplay != nil { endAirPlay(resume: false) }
        if let c = cast {
            // casting: the next one goes to the TV too, when it can
            if item.cast != nil {
                current = item
                live = item.live
                Task { @MainActor in try? await self.castLoad(c, item, at: item.live ? 0 : item.start, duration: 0) }
                return
            }
            note("cast: the TV can't play this one, back to the phone")
            endCast(resume: false)
            onCast?(true, "This one can't be cast: it plays on the phone")
        }
        guard let media = VLCMedia(url: item.url) else { return }
        buffering = true
        if !item.ua.isEmpty { media.addOption(":http-user-agent=\(item.ua)") }
        media.addOption(":network-caching=3000")
        media.addOption(":http-reconnect")
        if Self.softwareDecoding {
            // VLC's own decoder rather than the phone's chip: slower, but a way round pictures the chip gets wrong
            media.addOption(":codec=avcodec,none")
            media.addOption(":avcodec-hw=none")
        }
        if item.start > 1 && !item.live { media.addOption(":start-time=\(Int(item.start))") }
        for o in item.options { media.addOption(o) }
        let audio = PlayerItem.languages(item.audioLang)
        if !audio.isEmpty { media.addOption(":audio-language=\(audio)") }
        let subs = PlayerItem.languages(item.subLang)
        if !subs.isEmpty { media.addOption(":sub-language=\(subs)") }
        // long-form video: AirPlay then takes the app for a video app, and an Apple TV picked gets the picture (#84)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? AVAudioSession.sharedInstance().setActive(true)
        live = item.live
        current = item
        CleanAperture.visible = .zero
        let how = item.url.host == "127.0.0.1" ? "live, through the app"
            : item.url.path.lowercased().hasSuffix(".m3u8") ? "live, HLS" : "live"
        note("open: " + (item.live ? how : "film") + (Self.softwareDecoding ? ", VLC's decoder" : ""))
        player.media = media
        for f in item.subFiles { player.addPlaybackSlave(f.url, type: .subtitle, enforce: f.on) }
        applySubtitleLook()
        playing = autoplay
        if autoplay { player.play() } else { note("waiting, paused") }
        pip?.invalidatePlaybackState()
        onState?()
    }

    /// subtitle files added while it plays (OpenSubtitles): for the TV too, when casting
    private(set) var addedSubs: [(url: URL, lang: String)] = []

    /// what is playing: a live stream that stopped while paused starts again from it
    private(set) var current: PlayerItem?

    /// How subtitles look (the app's settings): the size (1 = VLC's own) and the colour of the letters (0xRRGGBB).
    /// Set through VLCKit's own calls where this VLCKit has them.
    static var subtitleScale: Float = 1
    static var subtitleColor: Int = 0xFFFFFF
    static var subtitleBold = false

    func applySubtitleLook() {
        let p = player as NSObject
        if p.responds(to: NSSelectorFromString("setCurrentSubTitleFontScale:")) {
            p.setValue(NSNumber(value: Self.subtitleScale), forKey: "currentSubTitleFontScale")
        }
        let color = NSSelectorFromString("setTextRendererFontColor:")
        if p.responds(to: color) { p.perform(color, with: NSNumber(value: Self.subtitleColor)) }
        let bold = NSSelectorFromString("setTextRendererFontForceBold:")
        if p.responds(to: bold) { p.perform(bold, with: NSNumber(value: Self.subtitleBold)) }
    }

    static var softwareDecoding: Bool {
        get { UserDefaults.standard.bool(forKey: "agh.softwareDecoding") }
        set { UserDefaults.standard.set(newValue, forKey: "agh.softwareDecoding") }
    }

    func seek(to t: Double) {
        let d = duration
        let at = d > 0 ? min(max(0, t), d - 1) : max(0, t)
        if let c = cast {
            c.seek(to: at)
            return
        }
        if let a = airplay {
            a.seek(to: CMTime(seconds: at, preferredTimescale: 600))
            return
        }
        player.time = VLCTime(number: NSNumber(value: Int64(at * 1000)))
        pip?.invalidatePlaybackState()
    }
    func seek(by s: Double) { seek(to: position + s) }

    func toggle() {
        if playing { pause() } else { play() }
    }

    func stop() {
        if inPip { pip?.stopPictureInPicture() }
        if airplay != nil { endAirPlay(resume: false) }
        if cast != nil { endCast(resume: false) }
        player.stop()
    }

    // MARK: casting

    /// To a Chromecast: the app connects to it (the Cast protocol), the phone offers the stream on the network, and
    /// the TV's player opens it from where the phone was. VLC stops meanwhile. Throws, with the phone playing on,
    /// when the TV can't be reached or can't play it.
    @MainActor
    func startCast(to device: CastDevice) async throws {
        guard let item = current, item.cast != nil else { throw CastError.failed("This stream can't be cast") }
        if airplay != nil { endAirPlay(resume: true) }
        if cast != nil { endCast(resume: false) }
        note("cast: connecting to \(device.name)")
        let s = CastSession(device: device)
        cast = s
        s.onStatus = { [weak self, weak s] st in
            guard let self, let s, self.cast === s else { return }
            self.castChanged(st)
        }
        let at = item.live ? 0 : position, d = duration
        do {
            try await s.connect()
            try await castLoad(s, item, at: at, duration: d)
        } catch {
            note("cast: \(error.localizedDescription)")
            if cast === s { endCast(resume: true, at: at) }
            throw error
        }
    }

    @MainActor
    private func castLoad(_ s: CastSession, _ item: PlayerItem, at: Double, duration d: Double) async throws {
        guard let what = item.cast else { throw CastError.failed("This stream can't be cast") }
        await freeProvider()
        watchRelay()
        guard let url = await CastRelay.shared.url(for: what.url, ua: item.ua, host: s.localHost) else {
            throw CastError.failed("The phone couldn't offer the stream on the network")
        }
        note("cast: \(s.device.name) opens it through the phone (\(what.type))")
        castDuration = d
        playing = true
        onState?()
        // subtitle files (a download's, OpenSubtitles'), as WebVTT from the phone: the TV can't show the ones
        // inside the video file
        var texts: [CastText] = []
        var on: Int?
        let files = item.subFiles.map { (url: $0.url, lang: "", on: $0.on) } + addedSubs.map { (url: $0.url, lang: $0.lang, on: false) }
        for (i, f) in files.enumerated() {
            guard let raw = try? String(contentsOf: f.url, encoding: .utf8) ?? String(contentsOf: f.url, encoding: .isoLatin1),
                  let u = CastRelay.shared.text(CastRelay.vtt(fromSRT: raw), number: texts.count + 1) else { continue }
            let name = f.lang.isEmpty ? f.url.deletingPathExtension().lastPathComponent : f.lang.uppercased()
            texts.append(CastText(url: u, name: name, lang: f.lang))
            if f.on || (castTextWanted != nil && i == files.count - 1 && castTextWanted == -1) { on = texts.count - 1 }
        }
        if let w = castTextWanted, w >= 0, w < texts.count { on = w }
        castTexts = texts.map(\.name)
        castTextOn = on
        castTextWanted = nil
        if !texts.isEmpty { note("cast: \(texts.count) subtitle file(s) to the TV") }
        try await s.load(url, contentType: what.type, live: item.live, start: at, duration: d,
                         title: item.title, subtitle: item.sub, image: nil, texts: texts, textOn: on)
        note("cast: playing on \(s.device.name)")
    }

    /// the subtitles the TV has (their names), and the one shown
    private(set) var castTexts: [String] = []
    private(set) var castTextOn: Int?
    /// the next cast load turns this one on (-1: the last, just added)
    private var castTextWanted: Int?

    func showCastText(_ i: Int?) {
        castTextOn = i
        cast?.showText(i)
        note("cast: subtitles \(i.map { castTexts.indices.contains($0) ? castTexts[$0] : "?" } ?? "off")")
    }

    /// A subtitle file added while it plays: VLC shows it, and the TV gets it (it plays on from where it is)
    func addSubtitle(_ file: URL, lang: String, select: Bool) {
        addedSubs.append((file, lang))
        guard let c = cast, var item = current else {
            player.addPlaybackSlave(file, type: .subtitle, enforce: select)
            return
        }
        if !item.live { item.start = position }
        castTextWanted = select ? -1 : castTextOn
        let at = item.live ? 0 : position, d = duration
        Task { @MainActor in
            do { try await self.castLoad(c, item, at: at, duration: d) } catch { self.note("cast: \(error.localizedDescription)") }
        }
    }

    /// What the TV said: playing or paused, and the end
    private func castChanged(_ st: CastStatus) {
        let was = playing
        if st.state == "PLAYING" || st.state == "BUFFERING" { playing = true } else if st.state == "PAUSED" { playing = false }
        if was != playing { onState?() }
        guard st.ended || st.state == "IDLE", let reason = st.ended ? "CLOSED" : st.idleReason else { onCast?(false, nil); return }
        switch reason {
        case "FINISHED":
            note("cast: the TV played it to the end")
            playing = false
            onCast?(true, "FINISHED")
        case "ERROR":
            note("cast: the TV couldn't play the stream")
            endCast(resume: true)
            onCast?(true, "The TV couldn't play this stream: it plays on the phone")
        case "CLOSED":
            // the app was in the background, and iOS closed the connection: the TV plays on, so connect again
            // to it, and never start the phone (the provider may allow one connection: the TV's would stop)
            note("cast: the connection to the TV closed, connecting again")
            reconnect()
        default:
            note("cast: stopped on the TV (\(reason))")
            endCast(resume: true, autoplay: false)
            onCast?(true, "Stopped on the TV")
        }
    }

    private var reconnecting = false

    /// To the TV again, to the player still playing there
    func reconnect() {
        guard let old = cast, !reconnecting else { return }
        reconnecting = true
        let last = old.status
        old.onStatus = nil
        old.close(stopTV: false)
        let s = CastSession(device: old.device)
        cast = s
        s.onStatus = { [weak self, weak s] st in
            guard let self, let s, self.cast === s, !self.reconnecting else { return }
            self.castChanged(st)
        }
        onCast?(false, nil)
        Task { @MainActor in
            var ok = false
            for attempt in 1...3 {
                do {
                    try await s.rejoin()
                    ok = true
                    break
                } catch {
                    self.note("cast: connecting again (\(attempt)): \(error.localizedDescription)")
                    if case CastError.failed(let m) = error, m.hasPrefix("Nothing plays") { break }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
            self.reconnecting = false
            guard self.cast === s else { return }
            if ok {
                self.note("cast: connected to \(s.device.name) again")
                self.castChanged(s.status)
            } else {
                // nothing plays there any more, or it can't be reached: the phone waits, paused, where it was
                self.endCast(resume: true, autoplay: false, at: last.now)
                self.onCast?(true, "Lost \(s.device.name). Press play to watch on the phone, or cast again")
            }
        }
    }

    /// Back to this phone (resume: VLC from where the TV was)
    func endCast(resume: Bool, autoplay: Bool = true, at: Double? = nil) {
        guard let c = cast else { return }
        let pos = at ?? position
        note("cast: back to this phone")
        c.onStatus = nil
        c.close(stopTV: true)
        CastRelay.shared.stop()
        cast = nil
        castTexts = []
        castTextOn = nil
        if resume, var item = current {
            if !item.live { item.start = pos }
            if autoplay {
                load(item)
            } else {
                // paused: VLC opens it only when play is pressed
                current = item
                player.media = nil
                playing = false
                onState?()
            }
        } else {
            playing = false
            onState?()
        }
    }

    /// AirPlay to a TV: the phone's own player plays `url` from where VLC was, and iOS sends it on
    func startAirPlay(_ url: URL) {
        guard airplay == nil, !airplayStarting, let item = current else { return }
        // the Apple TV opens the stream itself, without the app's user agent: through the phone, which has it (#84)
        guard url.scheme?.lowercased().hasPrefix("http") == true else { beginAirPlay(url, item); return }
        airplayStarting = true
        let at = item.live ? 0 : position
        Task { @MainActor in
            await self.freeProvider()
            let relayed = await CastRelay.shared.url(for: url, ua: item.ua, repackage: true)
            self.airplayStarting = false
            guard self.current?.url == item.url, self.cast == nil else { return }
            self.note(relayed != nil ? "AirPlay: the TV opens it through the phone" : "AirPlay: the TV opens it from the provider")
            self.beginAirPlay(relayed ?? url, item, at: at)
        }
    }

    /// VLC stopped, and its connection to the provider closed, with a moment for the provider to let it go: many
    /// allow one connection at a time, and the TV's would be refused (#84)
    @MainActor
    private func freeProvider() async {
        player.stop()
        let n = LiveRelay.shared.closeAll()
        if n > 0 { note("the phone's connection to the provider closed (\(n))") }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
    }

    /// what the relay says about the TV's requests, into What happened
    private func watchRelay() {
        CastRelay.shared.onLog = { [weak self] s in DispatchQueue.main.async { self?.note(s) } }
    }
    private var airplayStarting = false
    private var airplayErrors: NSObjectProtocol?

    private func beginAirPlay(_ url: URL, _ item: PlayerItem, at: Double? = nil) {
        guard airplay == nil else { return }
        let at = at ?? (item.live ? 0 : position)
        watchRelay()
        note("AirPlay: the phone's own player takes over")
        player.stop()
        var options: [String: Any] = [:]
        if !item.ua.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = ["User-Agent": item.ua] }
        let playerItem = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        let a = AVPlayer(playerItem: playerItem)
        a.allowsExternalPlayback = true
        a.usesExternalPlaybackWhileExternalScreenIsActive = true
        airplayLayer.player = a
        airplayLayer.videoGravity = .resizeAspect
        if let v = drawable.view {
            airplayLayer.frame = v.bounds
            v.layer.addSublayer(airplayLayer)
        }
        airplay = a
        airplayWatch = playerItem.observe(\.status) { [weak self] it, _ in
            DispatchQueue.main.async {
                switch it.status {
                case .readyToPlay:
                    self?.note("AirPlay: the stream opened")
                    // what the stream's picture is, for What happened: a channel with sound and no picture on the TV
                    // (#84) may carry video Apple's players don't take in HLS (H.265 in MPEG-TS)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak it] in
                        guard let self, let it, self.airplay?.currentItem === it else { return }
                        let size = it.presentationSize
                        let video = it.tracks.contains { $0.assetTrack?.mediaType == .video }
                        let ev = it.accessLog()?.events.last
                        self.note("AirPlay: picture \(Int(size.width))×\(Int(size.height))\(video ? ", a video track" : "")"
                                  + (ev.map { ", \(Int($0.indicatedBitrate / 1000)) kbit/s" } ?? ""))
                    }
                case .failed:
                    self?.note("AirPlay: \(it.error?.localizedDescription ?? "the stream couldn't be opened")")
                    self?.airPlayFailed()
                default: break
                }
            }
        }
        airplayErrors = NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: playerItem,
                                                               queue: .main) { [weak self] n in
            guard let e = (n.object as? AVPlayerItem)?.errorLog()?.events.last else { return }
            self?.note("AirPlay error \(e.errorStatusCode): \(e.errorComment ?? e.errorDomain)")
        }
        externalWatch = a.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] p, _ in
            let on = p.isExternalPlaybackActive
            DispatchQueue.main.async {
                self?.note(on ? "AirPlay: the picture is on the TV" : "AirPlay: the picture is back on the phone")
                self?.onAirPlayExternal?(on)
            }
        }
        if at > 1 { a.seek(to: CMTime(seconds: at, preferredTimescale: 600)) }
        playing = true
        a.play()
        onState?()
    }

    private func airPlayFailed() {
        guard airplay != nil else { return }
        note("AirPlay: the phone's player can't open this stream, VLC plays it (the sound goes to AirPlay)")
        endAirPlay(resume: true)
        onAirPlayFailed?()
    }

    /// Back to VLC (resume: from where the phone's player was)
    func endAirPlay(resume: Bool) {
        guard let a = airplay else { return }
        let at = position
        note("AirPlay: back to VLC")
        a.pause()
        airplayWatch = nil
        externalWatch = nil
        if let o = airplayErrors { NotificationCenter.default.removeObserver(o); airplayErrors = nil }
        airplayLayer.player = nil
        airplayLayer.removeFromSuperlayer()
        airplay = nil
        if cast == nil { CastRelay.shared.stop() }
        if resume, var item = current {
            if !item.live { item.start = at }
            load(item)
        }
    }

    fileprivate func pipReady(_ c: VLCPictureInPictureWindowControlling?) {
        let again = pip != nil && c != nil && pip !== c
        // VLC made a new picture (a new video track: HLS does that after a pause) while Picture in Picture was
        // showing the old one, which then stays grey: move it over to the new one
        let move = again && inPip
        pip = c
        let videos = player.videoTracks.map { "\($0.trackId)\($0.isSelected ? "*" : "")" }.joined(separator: " ")
        note(c == nil ? "PiP: not available" : again ? "PiP: ready again, a new one (video \(videos))" : "PiP: ready (video \(videos))")
        let mine = c.map { ObjectIdentifier($0 as AnyObject) }
        c?.stateChangeEventHandler = { [weak self] started in
            DispatchQueue.main.async {
                guard let self else { return }
                // an old picture's Picture in Picture ending after the new one took over
                if !started, self.pip.map({ ObjectIdentifier($0 as AnyObject) }) != mine {
                    self.note("PiP: the old one ended")
                    return
                }
                self.note(started ? "PiP: started" : "PiP: ended")
                self.inPip = started
                self.pipClock?.invalidate()
                self.pipClock = nil
                if started, self.live {
                    // live TV's length moves on with it (mediaLength), so pause stays a pause button
                    self.pipClock = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                        self?.pip?.invalidatePlaybackState()
                    }
                }
                // back to the app (not closed: then the app is still in the background) right after Picture in
                // Picture paused: that pause came with going back, so play on
                if !started, UIApplication.shared.applicationState != .background,
                   Date().timeIntervalSince(self.pausedByPip) < 2, !self.playing {
                    self.note("PiP: back in the app, playing on")
                    self.play()
                }
                self.onPip?(true, started)
            }
        }
        if move, let c {
            note("PiP: moving to the new picture")
            c.startPictureInPicture()
            return
        }
        onPip?(c != nil, false)
    }

    func startPip() { pip?.startPictureInPicture() }
    func stopPip() { pip?.stopPictureInPicture() }
}

// MARK: - the view: the picture and its controls

final class PlayerView: UIView, UIGestureRecognizerDelegate {
    enum Mode { case docked, mini, full }

    private(set) var item: PlayerItem
    var onEvent: (([String: Any]) -> Void)?
    /// more in the subtitles menu, from the app around the player (the Swift app: OpenSubtitles)
    var moreSubtitles: (() -> [UIMenuElement])?
    /// the page's player box, in the host's coordinates, and how the page shows it
    private var placed = CGRect.zero
    private var pageMode = Mode.docked
    private var covered = false
    private(set) var mode = Mode.docked
    weak var host: UIView?

    private let surface = UIView()
    private lazy var engine = PlayerEngine(surface: surface)

    private let controls = UIView()
    private let shade = CAGradientLayer()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let closeButton = UIButton(type: .system)     // full screen: back to the page
    private let subsButton = UIButton(type: .system)
    private let soundButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)      // the picture's size, the decoder, fill the screen
    private let pipButton = UIButton(type: .system)
    private let fullButton = UIButton(type: .system)
    private let castButton = UIButton(type: .system)      // a Chromecast (Casting.swift)
    private let routePicker = AVRoutePickerView()         // AirPlay: the system's own menu
    private var castIconSize: CGFloat = 0
    private var castIconOn = false
    private let castNote = UILabel()                      // "Playing on …", over the picture while it is on the TV
    private let playButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let slider = UISlider()
    private let timeLabel = UILabel()
    private let leftLabel = UILabel()
    private let miniBar = UIStackView()                    // mini player: open the title, stop
    private let expandButton = UIButton(type: .system)
    private let stopButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let message = UILabel()
    private let liveBadge = UILabel()
    private var leftGroup: UIVisualEffectView!     // subtitles · sound
    private var rightGroup: UIVisualEffectView!    // picture in picture · full screen
    private var groupButtons: [UIButton] { [subsButton, soundButton, castButton, pipButton, fullButton] }
    private let above = UILayoutGuide()            // the picture above the capsules
    private var reconnects = 0
    private var picked = false          // a track picked in the menu: kept
    private var loadedAt = Date()
    private var playingSince = Date.distantFuture

    private var ticker: Timer?
    private var hideAt = Date.distantFuture
    private var scrubbing = false
    private var lastReport = Date.distantPast
    private var started = false
    private var tracksSet = false
    private var finished = false
    private var stopping = false
    private var filled = false
    private var fullScreen: FullScreenController?
    private var wasPortrait = true
    private var fullByTurning = false
    private weak var keyBefore: UIWindow?
    private var sizeConstraints: [NSLayoutConstraint] = []

    init(item: PlayerItem) {
        self.item = item
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        build()
        engine.onPip = { [weak self] available, active in self?.pipChanged(available: available, active: active) }
        engine.onState = { [weak self] in self?.refreshPlayIcon() }
        VLCDialogs.shared.onMessage = { [weak self] text in self?.engine.note(text) }
        engine.onCast = { [weak self] ended, why in
            guard let self else { return }
            if ended, why == "FINISHED" {
                if !self.finished, !self.item.live {
                    self.finished = true
                    self.emit("ended", ["pos": self.engine.duration])
                }
            } else if ended {
                self.started = false
                self.castNoteText = why
            }
            self.showCastNote()
        }
        engine.onAirPlayExternal = { [weak self] on in
            guard let self else { return }
            // back on the phone while the sound still goes to AirPlay: AirPlay was turned off for the picture only
            if !on, !Self.airplayRoute { self.routeChanged() }
            self.showCastNote()
        }
        engine.onAirPlayFailed = { [weak self] in
            self?.castNoteText = "This stream can't go to AirPlay with its picture: the sound plays there"
        }
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        remoteCommands(on: true)
        NotificationCenter.default.addObserver(self, selector: #selector(turned), name: UIDevice.orientationDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leaving), name: UIApplication.willResignActiveNotification, object: nil)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        load(item)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: building

    private func build() {
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        pin(surface)
        pin(controls)
        shade.colors = [UIColor.black.withAlphaComponent(0.65).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.75).cgColor]
        shade.locations = [0, 0.3, 0.6, 1]
        controls.layer.addSublayer(shade)

        for (b, name, label) in [(closeButton, "arrow.left", "Leave full screen"), (subsButton, "captions.bubble", "Subtitles"),
                                 (soundButton, "waveform", "Sound"), (moreButton, "ellipsis", "More"),
                                 (pipButton, "pip.enter", "Picture in Picture"), (fullButton, "arrow.up.left.and.arrow.down.right", "Full screen"),
                                 (backButton, "gobackward.10", "Back 10 seconds"), (playButton, "pause.fill", "Play or pause"),
                                 (forwardButton, "goforward.10", "Forward 10 seconds")] {
            b.tintColor = .white
            b.accessibilityLabel = label
            b.setImage(UIImage(systemName: name), for: .normal)
            b.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(b)
        }
        closeButton.addTarget(self, action: #selector(leaveFull), for: .touchUpInside)
        fullButton.addTarget(self, action: #selector(fullTapped), for: .touchUpInside)
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        subsButton.showsMenuAsPrimaryAction = true
        subsButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.subtitleMenu() ?? []) }])
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreMenu() ?? []) }])
        soundButton.showsMenuAsPrimaryAction = true
        soundButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.soundMenu() ?? []) }])
        pipButton.isHidden = true
        // the small buttons sit side by side in two capsules at the bottom, as the system's player has them
        leftGroup = group([subsButton, soundButton])
        castButton.tintColor = .white
        castButton.accessibilityLabel = "Cast to a TV"
        castButton.translatesAutoresizingMaskIntoConstraints = false
        castButton.showsMenuAsPrimaryAction = true
        castButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self else { done([]); return }
            CastFinder.shared.menu(current: self.engine.cast?.device, castable: self.item.cast != nil, pick: { [weak self] r in self?.cast(to: r) }, done: done)
        }])
        routePicker.prioritizesVideoDevices = true
        routePicker.tintColor = .white
        routePicker.activeTintColor = item.accent
        routePicker.accessibilityLabel = "AirPlay"
        routePicker.translatesAutoresizingMaskIntoConstraints = false
        rightGroup = group([castButton, routePicker, pipButton, fullButton])
        castNote.textColor = .white
        castNote.font = .systemFont(ofSize: 15, weight: .semibold)
        castNote.textAlignment = .center
        castNote.numberOfLines = 2
        castNote.isHidden = true
        castNote.isUserInteractionEnabled = false
        castNote.translatesAutoresizingMaskIntoConstraints = false
        addSubview(castNote)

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
            l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            l.textColor = .white
            l.text = "0:00"
            l.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(l)
        }
        leftLabel.textAlignment = .right
        let dot = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: UIColor.systemRed])
        dot.append(NSAttributedString(string: "LIVE", attributes: [.foregroundColor: UIColor.white]))
        liveBadge.attributedText = dot
        liveBadge.font = .systemFont(ofSize: 13, weight: .bold)
        liveBadge.translatesAutoresizingMaskIntoConstraints = false
        liveBadge.isHidden = true
        controls.addSubview(liveBadge)
        slider.minimumTrackTintColor = item.accent
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.setThumbImage(Self.thumb(), for: .normal)
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.addTarget(self, action: #selector(scrubStart), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMove), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnd), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controls.addSubview(slider)

        var next = UIButton.Configuration.filled()
        next.baseBackgroundColor = item.accent
        next.baseForegroundColor = .white
        next.cornerStyle = .medium
        next.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        nextButton.configuration = next
        nextButton.translatesAutoresizingMaskIntoConstraints = false
        nextButton.isHidden = true
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        addSubview(nextButton)

        for (b, name, label) in [(expandButton, "arrow.up.left.and.arrow.down.right", "Open"), (stopButton, "xmark", "Stop")] {
            b.tintColor = .white
            b.accessibilityLabel = label
            icon(b, name, 14)
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            miniBar.addArrangedSubview(b)
        }
        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        stopButton.addTarget(self, action: #selector(stopTapped), for: .touchUpInside)
        miniBar.axis = .horizontal
        miniBar.spacing = 2
        miniBar.translatesAutoresizingMaskIntoConstraints = false
        miniBar.isHidden = true
        addSubview(miniBar)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false   // never in the way of the play button under it
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        message.textColor = .white
        message.font = .systemFont(ofSize: 14)
        message.numberOfLines = 0
        message.textAlignment = .center
        message.isHidden = true
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)

        let g = safeAreaLayoutGuide
        addLayoutGuide(above)
        NSLayoutConstraint.activate([
            above.topAnchor.constraint(equalTo: topAnchor),
            above.bottomAnchor.constraint(equalTo: leftGroup.topAnchor),
            closeButton.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 6),
            closeButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 4),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            moreButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -10),
            moreButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: closeButton.topAnchor, constant: 1),
            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -10),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),

            playButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            backButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            forwardButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),

            // from the bottom: the times, the seek bar over the whole width, the two capsules
            timeLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            timeLabel.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -6),
            leftLabel.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            leftLabel.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            slider.bottomAnchor.constraint(equalTo: timeLabel.topAnchor, constant: 2),
            leftGroup.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 12),
            leftGroup.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -4),
            rightGroup.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -12),
            rightGroup.centerYAnchor.constraint(equalTo: leftGroup.centerYAnchor),

            liveBadge.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            liveBadge.centerYAnchor.constraint(equalTo: slider.centerYAnchor),

            nextButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -12),
            nextButton.bottomAnchor.constraint(equalTo: rightGroup.topAnchor, constant: -10),

            miniBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            miniBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),

            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            castNote.centerXAnchor.constraint(equalTo: centerXAnchor),
            castNote.bottomAnchor.constraint(equalTo: playButton.topAnchor, constant: -14),
            castNote.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let up = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
        up.direction = .up
        let down = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
        down.direction = .down
        for r in [tap, double, pinch, up, down] as [UIGestureRecognizer] {
            r.delegate = self
            addGestureRecognizer(r)
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { glass() }
        #endif
        applyMode()
    }

    #if compiler(>=6.2)
    /// iOS 26: the controls in Liquid Glass, as the system's own player has them
    @available(iOS 26.0, *)
    private func glass() {
        // the round ones on their own; the small ones share their capsule's glass
        for b in [closeButton, moreButton, backButton, playButton, forwardButton, expandButton, stopButton] {
            var c = UIButton.Configuration.glass()
            c.cornerStyle = .capsule
            c.baseForegroundColor = .white
            c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
            b.configuration = c
        }
        for b in groupButtons {
            var c = UIButton.Configuration.plain()
            c.baseForegroundColor = .white
            c.contentInsets = .zero
            b.configuration = c
        }
        var next = UIButton.Configuration.prominentGlass()
        next.cornerStyle = .capsule
        next.baseForegroundColor = .white
        next.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
        nextButton.configuration = next
        nextButton.tintColor = item.accent
        for g in [leftGroup, rightGroup] {
            let e = UIGlassEffect()
            e.isInteractive = true
            g?.effect = e
        }
        slider.setThumbImage(nil, for: .normal)   // the system's glass knob
        // the glass carries the controls: a lighter shade over the picture
        shade.colors = [UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.4).cgColor]
    }
    #endif

    /// a capsule holding buttons side by side: frosted, or Liquid Glass on iOS 26
    private func group(_ buttons: [UIView]) -> UIVisualEffectView {
        let v = Capsule(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        v.translatesAutoresizingMaskIntoConstraints = false
        v.clipsToBounds = true
        v.layer.cornerCurve = .continuous
        let row = UIStackView(arrangedSubviews: buttons)
        row.axis = .horizontal
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        v.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: v.contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: v.contentView.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: v.contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: v.contentView.bottomAnchor),
        ])
        controls.addSubview(v)
        return v
    }

    /// the Google Cast icon (Assets: cast), at a size, tinted as the other buttons
    /// the Google Cast icon (Assets: cast), filled in while casting (cast-connected)
    private func castIcon(_ size: CGFloat) {
        castIconSize = size
        castIconOn = engine.cast != nil
        guard let cast = UIImage(named: castIconOn ? "cast-connected" : "cast") else { return }
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            cast.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
        }.withRenderingMode(.alwaysTemplate)
        if castButton.configuration != nil { castButton.configuration?.image = image } else { castButton.setImage(image, for: .normal) }
    }

    /// a button's symbol, at a size; a glass button keeps it in its configuration
    private func icon(_ b: UIButton, _ name: String, _ size: CGFloat) {
        let symbol = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        if b.configuration != nil {
            b.configuration?.image = UIImage(systemName: name)
            b.configuration?.preferredSymbolConfigurationForImage = symbol
        } else {
            b.setImage(UIImage(systemName: name, withConfiguration: symbol), for: .normal)
        }
    }

    private func pin(_ v: UIView) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 12, height: 12))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shade.frame = controls.bounds
        engine.drawable.update(surface.bounds)
        engine.airplayLayer.frame = surface.bounds
    }

    /// what shows in which mode, and how big
    private func applyMode() {
        let full = mode == .full, mini = mode == .mini
        let small: CGFloat = full ? 26 : 20
        icon(backButton, "gobackward.10", small)
        icon(forwardButton, "goforward.10", small)
        icon(closeButton, "arrow.left", 20)
        icon(moreButton, "ellipsis", full ? 20 : 16)
        let symbol: CGFloat = full ? 22 : 18
        icon(subsButton, "captions.bubble", symbol)
        icon(soundButton, "waveform", symbol)
        icon(pipButton, "pip.enter", symbol)
        castIcon(symbol + 2)
        icon(fullButton, full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", symbol - 2)
        refreshPlayIcon()
        NSLayoutConstraint.deactivate(sizeConstraints)
        let gap: CGFloat = full ? 40 : 26
        let side: CGFloat = full ? 50 : 40
        sizeConstraints = [
            backButton.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -gap),
            forwardButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: gap),
            // full screen and small in the corner: in the middle; in the page's box: in the middle of the picture
            // above the capsules (small, the capsules are hidden)
            full || mini ? playButton.centerYAnchor.constraint(equalTo: centerYAnchor)
                         : playButton.centerYAnchor.constraint(equalTo: above.centerYAnchor),
        ]
        for b in (groupButtons as [UIView]) + [routePicker] {
            sizeConstraints += [b.widthAnchor.constraint(equalToConstant: side), b.heightAnchor.constraint(equalToConstant: side)]
        }
        NSLayoutConstraint.activate(sizeConstraints)
        titleLabel.isHidden = !full
        subLabel.isHidden = !full
        closeButton.isHidden = !full
        moreButton.isHidden = mini
        leftGroup.isHidden = mini
        rightGroup.isHidden = mini
        pipButton.isHidden = mini || engine.pip == nil || !AVPictureInPictureController.isPictureInPictureSupported()
        for v in [backButton, forwardButton, slider, timeLabel, leftLabel] as [UIView] { v.isHidden = mini || item.live }
        liveBadge.isHidden = mini || !item.live
        miniBar.isHidden = !mini
        // small in the corner: rounded and lifted off the page, like Picture in Picture's window
        layer.cornerRadius = mini ? 12 : 0
        layer.cornerCurve = .continuous
        layer.masksToBounds = mini
        layer.borderWidth = mini ? 1 : 0
        layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        nextButton.isHidden = nextButton.isHidden || mini
        spinner.style = mini ? .medium : .large
    }

    // MARK: where it is

    /// The page's player box moved, changed or got covered (a menu or a dialog over it)
    func place(_ rect: CGRect?, pageMode: Mode?, covered: Bool) {
        if let rect { placed = rect }
        if let pageMode { self.pageMode = pageMode }
        self.covered = covered
        guard mode != .full else { return }
        frame = placed
        isHidden = rect == nil || covered || engine.inPip
        if mode != self.pageMode {
            mode = self.pageMode
            applyMode()
        }
        if filled && mode != .full { setFill(false) }
    }

    @objc private func fullTapped() { if mode == .full { leaveFull() } else { enterFull(turning: false) } }

    func enterFull(turning: Bool) {
        guard mode != .full, let top = Self.topController(from: self) else { return }
        fullByTurning = turning
        let vc = FullScreenController()
        fullScreen = vc
        mode = .full
        applyMode()
        removeFromSuperview()
        vc.view.addSubview(self)
        frame = vc.view.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isHidden = false
        // in a window of its own (the Swift app): that window decides how the phone may turn while full screen
        if let w = top.view.window, !w.isKeyWindow {
            keyBefore = w.windowScene?.keyWindow
            w.makeKey()
        }
        top.present(vc, animated: false)
        if let scene = top.view.window?.windowScene {
            wasPortrait = scene.interfaceOrientation.isPortrait
            if !turning && wasPortrait && UIDevice.current.userInterfaceIdiom == .phone {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
            }
        }
        showControls()
    }

    @objc func leaveFull() {
        guard mode == .full, let vc = fullScreen else { return }
        let scene = vc.view.window?.windowScene
        let back = wasPortrait && !fullByTurning && UIDevice.current.userInterfaceIdiom == .phone
        removeFromSuperview()
        autoresizingMask = []
        host?.addSubview(self)
        mode = pageMode
        fullScreen = nil
        applyMode()
        if filled { setFill(false) }
        frame = placed
        isHidden = covered || engine.inPip
        vc.dismiss(animated: false) {
            if back { scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in } }
        }
        keyBefore?.makeKey()
        keyBefore = nil
        showControls()
    }

    /// turned on its side on a title's page: full screen, as other video apps do; upright again: back
    @objc private func turned() {
        let o = UIDevice.current.orientation
        if o.isLandscape && mode == .docked && !isHidden && UIDevice.current.userInterfaceIdiom == .phone {
            enterFull(turning: true)
        } else if o == .portrait && mode == .full {
            leaveFull()
        }
    }

    private static func topController(from view: UIView) -> UIViewController? {
        var c = view.window?.rootViewController
        while let p = c?.presentedViewController { c = p }
        return c
    }

    // MARK: playing

    func load(_ next: PlayerItem) {
        item = next
        reconnects = 0
        picked = false
        loadedAt = Date()
        started = false
        tracksSet = false
        finished = false
        stopping = false
        lastReport = .distantPast
        titleLabel.text = item.title
        subLabel.text = item.sub
        nextButton.isHidden = true
        message.isHidden = true
        spinner.startAnimating()
        slider.value = 0
        engine.load(item)
        castNoteText = nil
        routeChanged(nil)   // AirPlay on already: the new stream goes there too
        applyMode()
        UIApplication.shared.isIdleTimerDisabled = true
        showControls()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        nowPlaying()
    }

    /// the page's lines over the picture: a live channel's programme changes as the guide moves on
    func setTitles(_ title: String?, _ sub: String?) {
        if let title { item.title = title; titleLabel.text = title }
        if let sub { item.sub = sub; subLabel.text = sub }
        nowPlaying()
    }

    private func emit(_ type: String, _ extra: [String: Any] = [:]) {
        var e: [String: Any] = ["token": item.token, "type": type, "pos": engine.position, "dur": engine.duration]
        e.merge(extra) { _, new in new }
        onEvent?(e)
    }

    private func tick() {
        showCastNote()
        if engine.airplay != nil || engine.cast != nil { tickAirPlay(); return }
        let p = engine.player
        let state = p.state
        let t = engine.position, d = engine.duration
        if state == .error {
            spinner.stopAnimating()
            if !finished {
                finished = true
                ticker?.invalidate()
                emit("error", ["message": "VLC could not play this video"])
            }
            return
        }
        if state == .stopped && started && !stopping && item.live && !engine.playing { return }   // paused: play connects again
        if state == .stopped && started && !stopping && item.live && reconnects < 3 && !finished {
            // a live stream that dropped: connect again, a few times
            engine.note("the stream dropped: connecting again")
            reconnects += 1
            started = false
            engine.load(item)
            return
        }
        if state == .stopped && started && !stopping {
            // VLC stops at the end of the file; elsewhere it lost the stream
            guard !finished else { return }
            finished = true
            if d > 0 && t > d - 15 { emit("ended", ["pos": d]) } else { emit("error", ["message": "The stream stopped"]) }
            return
        }
        if t > 0 { started = true }
        if engine.playing && state == .playing {
            if playingSince == .distantFuture { playingSince = Date() }
            if Date().timeIntervalSince(playingSince) > 60 { reconnects = 0 }
        } else { playingSince = .distantFuture }
        // waiting: before the first picture, while VLC says it is buffering and the clock stands still, or when
        // the clock has stood still for a few seconds while playing. VLC moves its clock only now and then, so one
        // tick without it moving says nothing.
        if t != lastT || !engine.playing { lastMoved = Date() }
        lastT = t
        let still = Date().timeIntervalSince(lastMoved)
        let waiting = !started || (engine.buffering && still > 1.5) || still > 4
        if waiting && state != .paused && engine.playing { spinner.startAnimating() } else { spinner.stopAnimating() }
        if started && !tracksSet { pickTracks() }
        // the film's own size, for trimming the chip's pictures (CleanAperture)
        if let v = (p.videoTracks.first(where: { $0.isSelected }) ?? p.videoTracks.first)?.video, v.width > 0, v.height > 0 {
            CleanAperture.visible = CGSize(width: Int(v.width), height: Int(v.height))
        } else if p.videoSize.width > 0 {
            CleanAperture.visible = p.videoSize
        }
        refreshPlayIcon()
        if !scrubbing && d > 0 && !item.live {
            slider.value = Float(t / d)
            timeLabel.text = Self.clock(t)
            leftLabel.text = "-" + Self.clock(max(0, d - t))
        }
        // "Next episode" in the credits: the last 5 minutes, or the last tenth of a short episode (player.js nearEnd)
        let credits = !item.live && !item.nextEp.isEmpty && d > 60 && d - t <= min(300, d * 0.1) && mode != .mini
        if credits && nextButton.isHidden { nextButton.configuration?.title = "Next episode · \(item.nextEp)" }
        nextButton.isHidden = !credits
        if engine.playing && Date() > hideAt { hideControls() }
        if started && Date().timeIntervalSince(lastReport) >= 5 {
            lastReport = Date()
            if !item.live { emit("time") }
            nowPlaying()
            engine.pip?.invalidatePlaybackState()
        }
    }
    private var lastT = -1.0
    private var lastMoved = Date()

    // MARK: casting

    /// To a Chromecast (nil: back to this phone)
    private func cast(to d: CastDevice?) {
        castNoteText = nil
        finished = false
        guard let d else {
            started = false
            engine.endCast(resume: true)
            showCastNote()
            return
        }
        spinner.startAnimating()
        castNoteText = "Connecting to \(d.name)…"
        Task { @MainActor [weak self] in
            do {
                try await self?.engine.startCast(to: d)
                self?.castNoteText = nil
            } catch {
                self?.started = false
                self?.castNoteText = error.localizedDescription
            }
            self?.showCastNote()
        }
    }

    /// AirPlay picked in the system's menu (or turned off): a TV gets the phone's own player, which iOS sends there
    /// with the picture; VLC only sends the sound
    static var airplayRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    @objc private func routeChanged(_ n: Notification? = nil) {
        let reason = (n?.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init) ?? .unknown
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopping else { return }
            let airplayOn = Self.airplayRoute
            if n != nil { self.engine.note("sound: \(airplayOn ? "to AirPlay" : "on the phone") (\(reason.rawValue))") }
            if airplayOn, self.engine.airplay == nil, self.engine.cast == nil {
                if let url = self.item.airplay ?? self.item.airplayFilm {
                    self.started = true
                    self.engine.startAirPlay(url)
                } else {
                    self.castNoteText = "Only the sound goes to AirPlay: the phone's own player can't open this kind of stream"
                }
            } else if !airplayOn, let a = self.engine.airplay, !a.isExternalPlaybackActive {
                // AirPlay turned off. (Stopping VLC for the phone's player changes the route for a moment too: that
                // is not it, as the phone's player is on the TV by then.)
                self.started = false
                self.engine.endAirPlay(resume: true)
            } else if !airplayOn, self.engine.airplay == nil {
                self.castNoteText = nil
            }
            self.showCastNote()
        }
    }

    /// a message over the picture instead of where it plays (AirPlay couldn't take the picture)
    private var castNoteText: String? {
        didSet { showCastNote() }
    }

    private func showCastNote() {
        // "Playing on" only once the TV says so: before, the phone showed it while the TV never started
        let on: String? = engine.cast.flatMap { c -> String? in
            switch c.status.state {
            case "PLAYING", "PAUSED": return "Playing on \(c.device.name)"
            case "BUFFERING": return "Opening on \(c.device.name)…"
            default: return nil
            }
        } ?? (engine.airplay?.isExternalPlaybackActive == true ? "Playing on AirPlay" : nil)
        let text = on ?? castNoteText
        castNote.text = text
        castNote.isHidden = text == nil || mode == .mini
        castButton.tintColor = engine.cast != nil ? item.accent : .white
        if (engine.cast != nil) != castIconOn, castIconSize > 0 { castIcon(castIconSize) }
    }

    /// the phone's own player playing to AirPlay, or a Chromecast: its clock, and the end of a film
    private func tickAirPlay() {
        if let c = engine.cast, c.status.state == "BUFFERING" || c.status.state.isEmpty { spinner.startAnimating() } else { spinner.stopAnimating() }
        let t = engine.position, d = engine.duration
        refreshPlayIcon()
        if !scrubbing && d > 0 && !item.live {
            slider.value = Float(t / d)
            timeLabel.text = Self.clock(t)
            leftLabel.text = "-" + Self.clock(max(0, d - t))
        }
        if engine.playing && Date() > hideAt { hideControls() }
        if Date().timeIntervalSince(lastReport) >= 5 {
            lastReport = Date()
            if !item.live && t > 0 { emit("time") }
            nowPlaying()
        }
        if engine.airplay != nil, !item.live, d > 0, t >= d - 1, !finished {
            finished = true
            emit("ended", ["pos": d])
        }
    }

    private func refreshPlayIcon() {
        icon(playButton, engine.playing ? "pause.fill" : "play.fill", mode == .full ? 40 : mode == .mini ? 20 : 30)
        // small in the corner: the round button's glass closer round it, so it fits the little picture
        if playButton.configuration != nil {
            let inset: CGFloat = mode == .mini ? 8 : 10
            playButton.configuration?.contentInsets = NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        }
    }

    /// The sound and subtitles the page wants (Settings › Languages, or picked for this title), once the file's tracks
    /// are known: by their language, as VLC's own audio- and sub-language don't always find them (a file's "nob" for
    /// the page's "no"). Without a subtitle wish only forced ones stay on: files mark full subtitles as default, and
    /// VLC turns those on. A track picked in the menu is never overridden.
    private func pickTracks() {
        let p = engine.player
        let subs = p.textTracks
        // the tracks come a moment after the picture; a file without subtitles has none to wait for
        guard !p.audioTracks.isEmpty, !subs.isEmpty || Date().timeIntervalSince(loadedAt) > 8 else { return }
        tracksSet = true
        guard !picked else { return }
        func codes(_ lang: String) -> Set<String> { Set(PlayerItem.languages(lang).split(separator: ",").map { String($0) }) }
        func lang(_ t: VLCMediaPlayer.Track) -> String { (t.language ?? "").lowercased() }
        func forced(_ t: VLCMediaPlayer.Track) -> Bool { "\(t.trackName) \(t.trackDescription ?? "")".lowercased().contains("forced") }
        if !item.audioLang.isEmpty {
            let want = codes(item.audioLang)
            if !p.audioTracks.contains(where: { $0.isSelected && want.contains(lang($0)) }),
               let t = p.audioTracks.first(where: { want.contains(lang($0)) }) {
                t.isSelectedExclusively = true
            }
        }
        if item.subLang.isEmpty {
            for t in subs where t.isSelected && !forced(t) { t.isSelected = false }
        } else {
            let want = codes(item.subLang)
            if !subs.contains(where: { $0.isSelected && want.contains(lang($0)) && !forced($0) }),
               let t = subs.first(where: { want.contains(lang($0)) && !forced($0) }) ?? subs.first(where: { want.contains(lang($0)) }) {
                t.isSelectedExclusively = true
            }
        }
    }

    private func soundMenu() -> [UIMenuElement] {
        let p = engine.player
        let sound: [UIMenuElement] = p.audioTracks.map { t -> UIMenuElement in
            let a = UIAction(title: t.trackName, state: t.isSelected ? .on : .off) { [weak self] _ in
                t.isSelectedExclusively = true
                self?.picked = true
                if let l = t.language, !l.isEmpty { self?.emit("picked", ["audio": true, "lang": l]) }
                self?.showControls()
            }
            a.subtitle = Self.about(t)
            return a
        }
        return [UIMenu(title: "Sound", options: .displayInline,
                       children: sound.isEmpty ? [UIAction(title: "No sound tracks", attributes: .disabled) { _ in }] : sound)]
    }

    /// "•••": what the picture is, which decoder makes it, and (full screen) whether it fills the screen
    private func moreMenu() -> [UIMenuElement] {
        let p = engine.player
        var items: [UIMenuElement] = []
        if let v = p.videoTracks.first(where: { $0.isSelected }) ?? p.videoTracks.first, let video = v.video {
            let a = UIAction(title: "Picture \(video.width)×\(video.height)", attributes: .disabled) { _ in }
            let shown = p.videoSize
            var about = [v.codecName()]
            if shown.width > 0 && (Int(shown.width) != Int(video.width) || Int(shown.height) != Int(video.height)) {
                about.append("shown \(Int(shown.width))×\(Int(shown.height))")
            }
            a.subtitle = about.filter { !$0.isEmpty }.joined(separator: " · ")
            items.append(a)
        }
        let soft = PlayerEngine.softwareDecoding
        let decoding = [
            UIAction(title: "The phone's chip", state: soft ? .off : .on) { [weak self] _ in self?.setDecoding(false) },
            UIAction(title: "VLC's own", state: soft ? .on : .off) { [weak self] _ in self?.setDecoding(true) },
        ]
        decoding[0].subtitle = "Faster, easier on the battery"
        decoding[1].subtitle = "If the picture looks wrong"
        items.append(UIMenu(title: "Decoding", options: .displayInline, children: decoding))
        let lines = engine.log.reversed().map { UIAction(title: $0, attributes: .disabled) { _ in } }
        items.append(UIMenu(title: "What happened", image: UIImage(systemName: "list.bullet.rectangle"),
                            children: lines.isEmpty ? [UIAction(title: "Nothing yet", attributes: .disabled) { _ in }] : lines))
        if mode == .full {
            items.append(UIAction(title: "Fill the screen", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"),
                                  state: filled ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.setFill(!self.filled)
            })
        }
        return items
    }

    /// another decoder: the film starts again where it is, with it
    private func setDecoding(_ software: Bool) {
        guard software != PlayerEngine.softwareDecoding else { return }
        PlayerEngine.softwareDecoding = software
        var again = item
        if !again.live { again.start = engine.position }
        load(again)
    }

    private func subtitleMenu() -> [UIMenuElement] {
        if engine.cast != nil { return castSubtitleMenu() }
        let p = engine.player
        let anySub = p.textTracks.contains { $0.isSelected }
        var subs: [UIMenuElement] = [UIAction(title: "Off", state: anySub ? .off : .on) { [weak self] _ in
            self?.engine.player.deselectAllTextTracks()
            self?.picked = true
            self?.emit("picked", ["audio": false, "lang": "off"])
            self?.showControls()
        }]
        subs += p.textTracks.map { t -> UIMenuElement in
            let a = UIAction(title: t.trackName, state: t.isSelected ? .on : .off) { [weak self] _ in
                t.isSelectedExclusively = true
                self?.picked = true
                if let l = t.language, !l.isEmpty { self?.emit("picked", ["audio": false, "lang": l]) }
                self?.showControls()
            }
            a.subtitle = Self.about(t)
            return a
        }
        var menus = [UIMenu(title: "Subtitles", options: .displayInline, children: subs)]
        if let more = moreSubtitles?(), !more.isEmpty { menus.append(UIMenu(title: "", options: .displayInline, children: more)) }
        return menus
    }

    /// Casting: the subtitle files the TV has. The ones inside the video file it can't show.
    private func castSubtitleMenu() -> [UIMenuElement] {
        var subs: [UIMenuElement] = [UIAction(title: "Off", state: engine.castTextOn == nil ? .on : .off) { [weak self] _ in
            self?.engine.showCastText(nil)
            self?.showControls()
        }]
        subs += engine.castTexts.enumerated().map { i, name in
            UIAction(title: name, state: engine.castTextOn == i ? .on : .off) { [weak self] _ in
                self?.engine.showCastText(i)
                self?.showControls()
            }
        }
        let about = UIAction(title: "Subtitles inside the video file can't be shown on the TV", attributes: .disabled) { _ in }
        var menus = [UIMenu(title: "Subtitles on the TV", options: .displayInline, children: subs + [about])]
        if let more = moreSubtitles?(), !more.isEmpty { menus.append(UIMenu(title: "", options: .displayInline, children: more)) }
        return menus
    }

    /// the subtitles' look changed in the settings
    func applySubtitleLook() { engine.applySubtitleLook() }

    /// a subtitle file (.srt) for what is playing, turned on (OpenSubtitles, or one saved with a download)
    func addSubtitle(_ file: URL, lang: String = "", select: Bool = true) {
        picked = picked || select
        engine.addSubtitle(file, lang: lang, select: select)
    }

    /// a track's format under its name in the menu: "PGS (picture) · Forced", "Text", "E-AC-3 · 6 channels"
    private static func about(_ t: VLCMediaPlayer.Track) -> String {
        var parts: [String] = []
        let codec = t.codecName()
        let four = String(bytes: withUnsafeBytes(of: t.fourcc.littleEndian) { Array($0) }, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        if t.type == .text {
            let pictures = ["pgs ", "dvbs", "spu ", "vobsub"].contains { four.lowercased().hasPrefix($0.trimmingCharacters(in: .whitespaces)) }
                || codec.lowercased().contains("pgs") || codec.lowercased().contains("dvd") || codec.lowercased().contains("dvb")
            parts.append(pictures ? "Picture (\(codec.isEmpty ? four : codec))" : "Text\(codec.isEmpty ? "" : " (\(codec))")")
        } else if !codec.isEmpty {
            parts.append(codec)
        }
        if let a = t.audio, a.channelsNumber > 0 { parts.append("\(a.channelsNumber) channels") }
        if "\(t.trackName) \(t.trackDescription ?? "")".lowercased().contains("forced") { parts.append("Forced") }
        if let l = t.language, !l.isEmpty { parts.append(l) }
        return parts.joined(separator: " · ")
    }

    private static func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: Picture in Picture

    private func pipChanged(available: Bool, active: Bool) {
        applyMode()
        if active {
            // the picture is in its own window: nothing left to show here
            if mode == .full { leaveFull() }
            isHidden = true
        } else {
            isHidden = placed == .zero || covered
        }
    }

    @objc private func pipTapped() { engine.startPip() }

    /// Home pressed while a film plays: it goes on in Picture in Picture
    @objc private func leaving() {
        // on a TV: nothing plays on the phone to keep in a window
        guard engine.cast == nil, engine.airplay == nil else { return }
        guard engine.playing, !engine.inPip, engine.pip != nil else { return }
        engine.startPip()
    }

    // MARK: the controls

    @objc private func backTapped() { engine.seek(by: -10); showControls() }
    @objc private func forwardTapped() { engine.seek(by: 10); showControls() }
    @objc private func playTapped() { engine.toggle(); refreshPlayIcon(); showControls() }
    @objc private func nextTapped() { nextButton.isHidden = true; emit("next") }
    @objc private func expandTapped() { emit("expand") }
    @objc private func stopTapped() { emit("closed") }

    @objc private func scrubStart() { scrubbing = true; showControls() }
    @objc private func scrubMove() {
        let d = engine.duration
        timeLabel.text = Self.clock(Double(slider.value) * d)
        leftLabel.text = "-" + Self.clock(max(0, d - Double(slider.value) * d))
        showControls()
    }
    @objc private func scrubEnd() {
        engine.seek(to: Double(slider.value) * engine.duration)
        scrubbing = false
        showControls()
    }

    @objc private func tapped() {
        if controls.alpha > 0.5 { hideControls() } else { showControls() }
    }

    /// a double tap on the left or right third: 10 seconds back or forward; in the middle: fill the screen
    @objc private func doubleTapped(_ r: UITapGestureRecognizer) {
        guard mode != .mini else { emit("expand"); return }
        if item.live { if mode == .full { setFill(!filled) }; showControls(); return }
        let x = r.location(in: self).x, w = bounds.width
        if x < w / 3 { engine.seek(by: -10) } else if x > w * 2 / 3 { engine.seek(by: 10) } else if mode == .full { setFill(!filled) }
        showControls()
    }

    /// live, full screen: a swipe up is the next channel, down the one before (as the page's channel list goes)
    @objc private func swiped(_ r: UISwipeGestureRecognizer) {
        guard item.live, mode == .full else { return }
        emit("zap", ["delta": r.direction == .up ? 1 : -1])
    }

    @objc private func pinched(_ r: UIPinchGestureRecognizer) {
        guard r.state == .ended else { return }
        if mode != .full && r.scale > 1.1 { enterFull(turning: false); return }
        if mode == .full && (r.scale > 1.05) != filled { setFill(!filled) }
    }

    /// the picture cut to the screen's shape, no black bars (full screen only), or whole
    private func setFill(_ on: Bool) {
        filled = on
        engine.player.videoFitMode = on ? .larger : .smaller
    }

    private func showControls() {
        UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
        hideAt = Date().addingTimeInterval(mode == .mini ? 2.5 : 4)
        fullScreen?.chrome(hidden: false)
    }

    private func hideControls() {
        guard !scrubbing else { return }
        UIView.animate(withDuration: 0.3) { self.controls.alpha = 0 }
        hideAt = .distantFuture
        fullScreen?.chrome(hidden: true)
    }

    func gestureRecognizer(_ r: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let v = touch.view else { return true }
        return !(v is UIControl) && !(v.superview is UIControl)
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
            c.playCommand.addTarget { [weak self] _ in self?.engine.play(); return .success },
            c.pauseCommand.addTarget { [weak self] _ in self?.engine.pause(); return .success },
            c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.engine.toggle(); return .success },
            c.skipForwardCommand.addTarget { [weak self] _ in self?.engine.seek(by: 10); return .success },
            c.skipBackwardCommand.addTarget { [weak self] _ in self?.engine.seek(by: -10); return .success },
            c.changePlaybackPositionCommand.addTarget { [weak self] e in
                guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                self.engine.seek(to: e.positionTime)
                return .success
            },
        ]
    }

    private func nowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.sub.isEmpty ? item.title : "\(item.title) · \(item.sub)",
            MPMediaItemPropertyPlaybackDuration: engine.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: engine.position,
            MPNowPlayingInfoPropertyPlaybackRate: engine.playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: item.live,
        ]
    }

    // MARK: stopping

    func stop() {
        stopping = true
        ticker?.invalidate()
        ticker = nil
        if mode == .full { leaveFull() }
        engine.stop()
        remoteCommands(on: false)
        UIApplication.shared.isIdleTimerDisabled = false
        removeFromSuperview()
    }
}

/// Full screen: the player over everything, without the clock and the home indicator while the controls are away
final class FullScreenController: UIViewController {
    private var bare = false

    override func loadView() {
        view = UIView()
        view.backgroundColor = .black
        modalPresentationStyle = .overFullScreen
    }

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func chrome(hidden: Bool) {
        bare = hidden
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { bare }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
}
