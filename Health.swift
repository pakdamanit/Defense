import Foundation
import Darwin

enum Reading: Equatable {
    case untested, disabled, restricted, failed, timedOut, missing, ok(Int)

    var value: Int? { if case let .ok(ms) = self { return ms }; return nil }
    var bar: Int {
        switch self {
        case .untested, .disabled, .restricted: return -1
        case .ok(let ms): return max(1, ms)
        default: return 0
        }
    }
    var label: String {
        switch self {
        case .untested: return "Waiting"
        case .disabled: return "Off"
        case .restricted: return "Skipped"
        case .failed: return "Failed"
        case .timedOut: return "Timeout"
        case .missing: return "Not connected"
        case .ok(let ms): return "\(ms) ms"
        }
    }
}

struct Traffic {
    let up: Int64
    let down: Int64
    let time: TimeInterval
    func rates(since previous: Traffic?) -> (up: Double, down: Double)? {
        guard let old = previous, time > old.time, up >= old.up, down >= old.down else { return nil }
        return (Double(up - old.up)/(time - old.time), Double(down - old.down)/(time - old.time))
    }
    static func format(_ rate: Double?) -> String {
        guard let rate else { return "—" }
        if rate >= 1e6 { return String(format:"%.1f MB/s",rate/1e6) }
        if rate >= 1000 { return String(format:"%.1f KB/s",rate/1000) }
        return "\(Int(rate)) B/s"
    }
}

struct Health {
    var vpn = Reading.untested      // through the VPN app's local port
    var tunnel = Reading.untested   // through the Defense tunnel, while protection is on
    var direct = Reading.disabled   // without VPN, only when allowed and protection is off
    var dns = Reading.disabled
    var hasNetwork = true
    var partial = false             // one test site opened, the other did not

    /// What the graph shows. A half-working connection is drawn as a failure.
    var bar: Int { partial ? 0 : vpn.bar }
    var good: Bool { !partial && vpn.bar > 0 && tunnel.bar != 0 && direct.bar != 0 && dns.bar != 0 && (vpn.value ?? 0) < Health.slow }
    static let fast = 300, slow = 600 // ms, for one answer on an open connection
    /// Answers "is it my Internet, my VPN, or something else?"
    var summary: String {
        if !hasNetwork { return "No Internet connection. Check Wi-Fi or cable." }
        if vpn == .untested { return "Checking…" }
        if vpn == .missing { return "Your VPN is closed or not connected." }
        if vpn.bar == 0 {
            if direct.bar > 0 { return "VPN problem. Your Internet works, the VPN does not." }
            if direct.bar == 0 { return "Internet problem. Nothing works, even without VPN." }
            return "VPN is not answering. It may be the VPN or your Internet."
        }
        if tunnel.bar == 0 { return "VPN works, but the tunnel is not answering yet." }
        if partial { return "Some sites do not open. Try another server in your VPN app." }
        if direct.bar == 0 { return "VPN works. The test without VPN failed." }
        if dns.bar == 0 { return "DNS problem. Site names are not resolving." }
        if let ms = vpn.value, ms >= Health.slow {
            if let base = direct.value { return base >= 1500 ? "Your Internet is slow." : "Your VPN is slow. Your Internet is fine." }
            return "Connection is slow."
        }
        return "Connection is good."
    }

    static func parseDNS(_ status:Int32, _ output:String) -> Reading {
        guard status == 0, output.contains("status: NOERROR"),
              let line = output.split(whereSeparator:\.isNewline).first(where: { $0.hasPrefix(";; Query time:") }),
              let token = line.split(whereSeparator:\.isWhitespace).dropFirst(3).first,
              let ms = Int(token), ms >= 0 else { return .failed }
        for row in output.split(whereSeparator:\.isNewline) where !row.hasPrefix(";") {
            let fields = row.split(whereSeparator:\.isWhitespace)
            var ip = in_addr()
            if fields.count == 5, fields[3] == "A", inet_pton(AF_INET,String(fields[4]),&ip) == 1 { return .ok(ms) }
        }
        return .failed
    }

    static func second(_ status: Int32, _ output: String, expected: String) -> Reading {
        let answers = output.split(whereSeparator: \.isNewline).map { http(status, String($0), expected: expected) }
        if let bad = answers.first(where: { $0.value == nil }) { return bad }
        return answers.count == 2 ? answers[1] : http(status == 0 ? -1 : status, "", expected: expected)
    }
    static func http(_ status:Int32, _ output:String, expected:String) -> Reading {
        let parts = output.split(separator:"|")
        guard status == 0, parts.count == 2, parts[0] == expected, let t = Double(parts[1]),
              t.isFinite, (0...60).contains(t) else {
            if status == 7 { return .missing }
            return status == 28 ? .timedOut : .failed
        }
        return .ok(max(1,Int((t*1000).rounded())))
    }
}

extension Probe {
    static func scheme(_ kind: Engine.ProxyKind) -> String { kind == .socks ? "socks5h" : "http" }

    /// Asks the port with a SOCKS5 hello. Returns nil when nothing listens there.
    static func proxyKind(_ port: Int) -> Engine.ProxyKind? {
        guard (1...65535).contains(port), listening(port) else { return nil }
        let script = "printf '\\005\\001\\000' | /usr/bin/nc -w 1 127.0.0.1 \(port) | /usr/bin/head -c 2 | /usr/bin/xxd -p"
        return run("/bin/sh", ["-c", script]).1.hasPrefix("0500") ? .socks : .http
    }

    /// Asks twice on one connection and times the second answer, as VPN apps do.
    /// The first also contains the set-up (name, TLS), about five trips instead of one.
    private static func fetch(_ url: String, expected: String, _ options: [String]) -> Reading {
        let (status, data) = run("/usr/bin/curl", ["-q", "--fail-early", "--connect-timeout", "4", "--max-time", "6", "-s",
                                                   "-w", "%{http_code}|%{time_total}\n"] + options + ["-o", "/dev/null", "-o", "/dev/null", url, url])
        return Health.second(status, data, expected: expected)
    }

    static func check(port: Int?, interface: String?, state: GuardState, compare: Bool) -> Health {
        var h = Health()
        h.hasNetwork = interface != nil
        guard let port, present(port) else { h.vpn = .missing; return h }
        // Two companies, because one site can work while the rest of the Internet does not.
        let google = "https://www.gstatic.com/generate_204", cloudflare = "https://cp.cloudflare.com/generate_204"
        var vpn = Reading.untested, tunnel = Reading.untested, paths = (Reading.disabled, Reading.disabled)
        // All at once, so one slow answer does not hold up the others. Each job writes only its own value.
        let group = DispatchGroup(), queue = DispatchQueue.global(qos: .utility)
        queue.async(group: group) {
            // Mixed and HTTP ports both answer here. A SOCKS-only port needs the second form.
            for kind in port == express ? [Engine.ProxyKind.socks] : [.socks, .http] where vpn.bar <= 0 && vpn != .timedOut {
                guard let way = options(port, kind) else { vpn = .failed; break }
                vpn = fetch(google, expected: "204", way)
            }
        }
        if state == .on {
            queue.async(group: group) { tunnel = fetch(cloudflare, expected: "204", ["--noproxy", "*", "-4"]) }
        }
        // ExpressVPN takes over the real network too, so there is nothing to compare with.
        queue.async(group: group) { paths = comparePaths(enabled: compare, interface: port == express ? nil : interface, state: state) }
        group.wait()
        // Only one path answered. Ask the silent one for the other site: is it the path, or only that site?
        if state == .on && (vpn.bar > 0) != (tunnel.bar > 0) {
            if vpn.bar > 0 {
                let again = fetch(google, expected: "204", ["--noproxy", "*", "-4"])
                if again.bar > 0 { tunnel = again; h.partial = true }
            } else {
                let again = options(port, nil).map { fetch(cloudflare, expected: "204", $0) } ?? .failed
                if again.bar > 0 { vpn = again; h.partial = true }
            }
        }
        h.vpn = vpn == .missing ? .failed : vpn
        h.tunnel = tunnel == .missing ? .failed : tunnel
        (h.direct, h.dns) = paths
        return h
    }

    /// Apple's own check page. A Wi-Fi login page also answers 200, so the text must match.
    static func applePage(_ status: Int32, _ output: String) -> Reading {
        let lines = output.components(separatedBy: "\n")
        let result = Health.http(status, lines.last ?? "", expected: "200")
        return result.value != nil && !output.contains("<BODY>Success</BODY>") ? .failed : result
    }

    /// Shows the real IP to Apple, so it is opt-in and never runs while protection is on.
    /// Not https://1.1.1.1: some networks block it, which looks like a dead Internet.
    static func comparePaths(enabled: Bool, interface: String?, state: GuardState) -> (Reading, Reading) {
        guard enabled else { return (.disabled, .disabled) }
        guard !Task.isCancelled, state == .off, let interface,
              interface.range(of: #"^en[0-9]+\z"#, options: .regularExpression) != nil else { return (.restricted, .restricted) }
        let options = ["--noproxy", "*", "--interface", interface]
        let (code, page) = run("/usr/bin/curl", ["-q", "-4", "--connect-timeout", "4", "--max-time", "6", "-s",
                                                 "-w", "\n%{http_code}|%{time_total}"] + options + ["http://captive.apple.com/hotspot-detect.html"])
        // Code 6: the name was not found. An address without a name tells a DNS problem from a dead Internet.
        let direct = code == 6 ? fetch("http://1.1.1.1/", expected: "301", options) : applePage(code, page)
        let (status, dns) = run("/usr/bin/dig", ["+time=2", "+tries=1", "+noall", "+comments", "+answer", "+stats", "www.gstatic.com", "A"])
        return (direct == .missing ? .failed : direct, Health.parseDNS(status, dns))
    }
}
