#if canImport(Network)
import Foundation
import Network

/// A live channel through the app itself (server-rs/src/stream.rs, hold=1): the provider's stream is read as it
/// comes whether the player reads it or not. A paused player stops reading, and a provider whose connection stands
/// still for a while closes it; playing again then meant connecting again, which ends Picture in Picture. Here the
/// connection keeps going and what arrives meanwhile waits (up to 160 MB), so play carries on where it paused.
///
/// The player gets http://127.0.0.1:<port>/live/<token>; the provider's link and user agent stay in here.
///
/// With a fallback (an Xtream channel's HLS link, when its MPEG-TS one is tried first): if the provider refuses the
/// first link or can't be reached, the player is sent on to the fallback (302), and plays that directly.
public final class LiveRelay: @unchecked Sendable {
    public static let shared = LiveRelay()
    static let holdBytes = 160 * 1024 * 1024

    private let queue = DispatchQueue(label: "agh.relay")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var waiting: [CheckedContinuation<UInt16?, Never>] = []
    private var links: [String: (url: URL, ua: String, fallback: URL?)] = [:]
    private var pipes: [ObjectIdentifier: Pipe] = [:]

    /// the link the player plays for a live channel, or nil when the relay can't start
    public func url(for upstream: String, ua: String, fallback: String? = nil) async -> URL? {
        guard let u = URL(string: upstream), let s = u.scheme?.lowercased(), s == "http" || s == "https" else { return nil }
        let back = fallback.flatMap { URL(string: $0) }
        guard let port = await start() else { return nil }
        let token = UUID().uuidString.lowercased()
        queue.sync {
            if links.count > 50 { links.removeAll() }
            links[token] = (u, ua, back)
        }
        return URL(string: "http://127.0.0.1:\(port)/live/\(token).ts")
    }

    private func start() async -> UInt16? {
        await withCheckedContinuation { (c: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                if self.port != 0 { c.resume(returning: self.port); return }
                self.waiting.append(c)
                guard self.listener == nil else { return }
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
                params.allowLocalEndpointReuse = true
                guard let l = try? NWListener(using: params) else { self.finishStart(nil); return }
                self.listener = l
                l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                l.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready: self.finishStart(l.port?.rawValue)
                    case .failed, .cancelled:
                        self.listener = nil
                        self.port = 0
                        self.finishStart(nil)
                    default: break
                    }
                }
                l.start(queue: self.queue)
            }
        }
    }

    private func finishStart(_ p: UInt16?) {
        port = p ?? 0
        let w = waiting
        waiting = []
        for c in w { c.resume(returning: p) }
    }

    // MARK: one player's connection

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(conn, Data())
    }

    private func readRequest(_ conn: NWConnection, _ got: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = got
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.serve(conn, String(decoding: buf[..<end.lowerBound], as: UTF8.self))
            } else if error != nil || done || buf.count > 65_536 {
                conn.cancel()
            } else {
                self.readRequest(conn, buf)
            }
        }
    }

    private func serve(_ conn: NWConnection, _ head: String) {
        let parts = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { reply(conn, "400 Bad Request"); return }
        let path = String(parts[1])
        guard path.hasPrefix("/live/") else { reply(conn, "404 Not Found"); return }
        let token = String(path.dropFirst(6).prefix { $0 != "." && $0 != "?" })
        guard let link = links[token] else { reply(conn, "404 Not Found"); return }
        let pipe = Pipe(conn: conn, relay: self, fallback: link.fallback)
        pipes[ObjectIdentifier(pipe)] = pipe
        conn.stateUpdateHandler = { [weak pipe] st in
            switch st {
            case .failed, .cancelled: pipe?.close()
            default: break
            }
        }
        if parts[0] == "HEAD" {
            pipe.headOnly = true
        }
        pipe.open(link.url, ua: link.ua, queue: queue)
    }

    private func reply(_ conn: NWConnection, _ status: String) {
        conn.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                  completion: .contentProcessed { _ in conn.cancel() })
    }

    fileprivate func gone(_ p: Pipe) { pipes[ObjectIdentifier(p)] = nil }

    /// Closes every connection to the provider now (a TV takes the stream over, and many providers allow one
    /// connection at a time). Returns how many were open.
    @discardableResult
    public func closeAll() -> Int {
        queue.sync {
            let open = Array(pipes.values)
            for p in open { p.close() }
            return open.count
        }
    }

    /// the provider -> what waits -> the player
    fileprivate final class Pipe: NSObject, URLSessionDataDelegate {
        let conn: NWConnection
        weak var relay: LiveRelay?
        let fallback: URL?
        var headOnly = false
        private var session: URLSession?
        private var waitingData: [Data] = []
        private var size = 0
        private var ended = false
        private var sending = false
        private var closed = false
        private var answered = false
        private var headQueued = false

        init(conn: NWConnection, relay: LiveRelay, fallback: URL?) {
            self.conn = conn
            self.relay = relay
            self.fallback = fallback
        }

        /// the provider said no: on to the fallback, or a bad gateway
        private func refuse() {
            if let fallback {
                answer("HTTP/1.1 302 Found\r\nLocation: \(fallback.absoluteString)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            } else {
                answer("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            }
        }

        func open(_ url: URL, ua: String, queue: DispatchQueue) {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 1
            q.underlyingQueue = queue
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 7 * 24 * 3600
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
            session = s
            var r = URLRequest(url: url)
            if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
            s.dataTask(with: r).resume()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 200
            let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "video/mp2t"
            // an error page instead of video (some providers answer 200 with one)
            guard (200..<300).contains(code), !type.lowercased().hasPrefix("text/html") else {
                refuse()
                ended = true
                completionHandler(.cancel)
                pump()
                return
            }
            answer("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
            if headOnly { ended = true; completionHandler(.cancel); pump(); return }
            completionHandler(.allow)
        }

        private func answer(_ head: String) {
            answered = true
            headQueued = true
            waitingData.insert(Data(head.utf8), at: 0)
            size += head.utf8.count
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !closed else { return }
            waitingData.append(data)
            size += data.count
            // too much waiting: the oldest goes (never the answer's head, sent first)
            while size > LiveRelay.holdBytes, waitingData.count > 1 {
                size -= waitingData.remove(at: headQueued ? 1 : 0).count
            }
            pump()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if !answered { refuse() }
            ended = true
            pump()
        }

        private func pump() {
            guard !sending, !closed else { return }
            if waitingData.isEmpty {
                if ended { conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.close() }) }
                return
            }
            // a few pieces at once
            var out = Data()
            while let first = waitingData.first, out.count + first.count <= 512 * 1024 || out.isEmpty {
                out.append(waitingData.removeFirst())
            }
            size -= out.count
            headQueued = false
            sending = true
            conn.send(content: out, completion: .contentProcessed { [weak self] err in
                guard let self else { return }
                self.sending = false
                if err != nil { self.close() } else { self.pump() }
            })
        }

        func close() {
            guard !closed else { return }
            closed = true
            session?.invalidateAndCancel()
            session = nil
            waitingData = []
            conn.cancel()
            relay?.gone(self)
        }
    }
}
#endif
