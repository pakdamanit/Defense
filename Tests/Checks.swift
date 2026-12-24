#if TEST_GUARD
import AppKit
import SwiftUI

@main struct Checks {
    static func check(_ name: String, _ passed: Bool) {
        print(passed ? "PASS" : "FAIL", name)
        if !passed { Darwin.exit(1) }
    }
    static func health() {
        let ok = Reading.ok(120)
        check("latency", Health.http(0, "204|0.120", expected: "204") == ok)
        check("times the second answer", Health.second(0, "204|0.9\n204|0.120\n", expected: "204") == ok)
        check("first answer failed", Health.second(28, "000|6\n", expected: "204") == .timedOut)
        check("second answer failed", Health.second(28, "204|0.9\n000|6\n", expected: "204") == .timedOut)
        check("login page twice", Health.second(0, "200|0.1\n200|0.1\n", expected: "204") == .failed)
        check("no output", Health.second(-1, "", expected: "204") == .failed)
        check("captive portal", Health.http(0, "200|0.1", expected: "204") == .failed)
        check("timeout", Health.http(28, "000|6", expected: "204") == .timedOut)
        let answer = ";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\nwww.gstatic.com. 100 IN A 192.0.2.1\n;; Query time: 0 msec"
        check("dns ok", Health.parseDNS(0, answer) == .ok(0))
        let apple = "<HTML><BODY>Success</BODY></HTML>\n200|0.250"
        check("apple page", Probe.applePage(0, apple) == .ok(250) && Probe.applePage(28, "\n000|6") == .timedOut)
        check("wifi login page is not Internet", Probe.applePage(0, "<HTML>Log in</HTML>\n200|0.1") == .failed)
        check("dns servfail", Health.parseDNS(0, answer.replacingOccurrences(of: "NOERROR", with: "SERVFAIL")) == .failed)
        check("blames VPN", Health(vpn: .timedOut, direct: ok, dns: ok).summary.hasPrefix("VPN problem"))
        check("blames Internet", Health(vpn: .failed, direct: .failed).summary.hasPrefix("Internet problem"))
        check("does not guess", Health(vpn: .failed).summary.contains("may be"))
        check("slow VPN", Health(vpn: .ok(2100), direct: ok, dns: ok).summary.hasPrefix("Your VPN is slow"))
        check("slow Internet", Health(vpn: .ok(2100), direct: .ok(1700), dns: ok).summary == "Your Internet is slow.")
        check("dead tunnel", !Health(vpn: ok, tunnel: .failed).good)
        let half = Health(vpn: ok, tunnel: ok, partial: true)
        check("one dead site is not good", !half.good && half.bar == 0 && half.summary.hasPrefix("Some sites"))
        check("good", Health(vpn: ok, tunnel: ok).good && Health(vpn: ok).good)
        check("direct test is opt-in", Probe.comparePaths(enabled: false, interface: "en0", state: .off) == (.disabled, .disabled))
        for state in [GuardState.on, .broken, .restarted] {
            check("no direct test while \(state)", Probe.comparePaths(enabled: true, interface: "en0", state: state) == (.restricted, .restricted))
        }
        let a = Traffic(up: 100, down: 500, time: 2), b = Traffic(up: 300, down: 3500, time: 4)
        check("rates", b.rates(since: a)?.down == 1500 && a.rates(since: b) == nil)
    }
    static func identity() {
        check("trace", Exit.parse("fl=1\nip=192.0.2.1\nloc=DE\n") == Exit(ip: "192.0.2.1", country: "DE"))
        check("flag", Exit(ip: "", country: "DE").flag == "🇩🇪" && Exit(ip: "", country: "T1").flag.isEmpty)
        check("bad trace", Exit.parse("<html>") == nil)
        let berlin = TimeZone(identifier: "Europe/Berlin")!, tehran = TimeZone(identifier: "Asia/Tehran")!
        check("Berlin fits DE and NL", Exit.matches(country: "DE", zone: berlin) && Exit.matches(country: "NL", zone: berlin))
        check("Tehran does not fit DE", !Exit.matches(country: "DE", zone: tehran))
    }

    @MainActor static func main() async throws {
        health(); identity()
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/test-output")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for key in ["startupAnswered", "resuming"] { UserDefaults.standard.removeObject(forKey: key) }
        let m = Model()
        m.folder = folder
        m.routes = []
        let v2ray = #"{"routing":{"rules":[{"outboundTag":"direct","type":"field","domain":["domain:ir","domain:example.org"]},{"outboundTag":"direct","type":"field","ip":["geoip:ir","geoip:private"]}]}}"#
        check("import V2Ray", m.add(v2ray) && m.routes.count == 4)
        check("no duplicates", m.add(".IR") && m.routes.count == 4)
        check("add network", m.add("198.51.100.0/24") && m.routes.first?.kind == .network)
        for bad in ["https://x.com/a", "0.0.0.0/0", "geoip:US", "a_b", ""] { check("reject '\(bad)'", !m.add(bad)) }
        check("list for the root part", Set(Engine.entries(m.routes)) == ["network:198.51.100.0/24", "suffix:ir", "suffix:example.org", "country:IR", "local:private"])

        func settle() async throws { while m.working { try await Task.sleep(nanoseconds: 1_000_000) } }
        m.manualPort = 7897
        check("no startup question while off", !m.suggestStartup)
        check("starts off", m.state == .off && m.page == .home && !m.ready)
        m.toggle(); check("busy while changing", m.working && m.suggestStartup); try await settle()
        check("one click on, VPN closed or not", m.state == .on && m.protectedAt != nil && !m.needsApply && m.ready && [7897, Probe.express].contains(Guard.testPort))
        m.add("example.com"); check("change is pending", m.needsApply)
        try await Task.sleep(nanoseconds: 1_600_000_000); try await settle()
        check("change becomes active by itself", !m.needsApply && m.state == .on)
        Guard.testError = Issue(Guard.message("DEFENSE-ERROR config\n"))
        m.add("example.net"); try await Task.sleep(nanoseconds: 1_600_000_000); try await settle()
        check("failed change is explained and stays on", m.state == .on && m.needsApply && m.problem.contains("Direct list"))
        Guard.testError = nil; m.apply(); try await settle(); check("second try", !m.needsApply && m.problem.isEmpty)
        m.snap.health = Health(vpn: .missing); m.toggle()
        check("VPN closed: asks before turning off", m.asksOff && !m.working && m.state == .on)
        try shot(m, "asksoff", folder); m.keepOn(); check("keep on", !m.asksOff && m.state == .on)
        m.toggle(); m.turnOff(); try await settle(); check("turn off anyway", m.state == .off && !m.asksOff)
        m.toggle(); try await settle(); Guard.testState = .off; m.syncState()
        check("turned off from outside: explained", m.state == .off && !m.problem.isEmpty)
        m.toggle(); try await settle()
        m.snap.health = Health(vpn: .ok(212), tunnel: .ok(240))
        m.toggle(); try await settle(); check("one click off", m.state == .off && m.protectedAt == nil)
        Guard.testError = Issue(Guard.message("DEFENSE-ERROR network\n"))
        m.toggle(); try await settle()
        check("failure is explained", m.state == .off && m.problem.contains("Nothing was changed"))
        Model.retryDelay = 50_000_000; Guard.testCalls = 0; Guard.testFailOnce = true
        check("failure on purpose is not repeated", !Guard.issue("DEFENSE-ERROR network").again && !Guard.issue("").again)
        Guard.testError = Guard.issue("DEFENSE-ERROR timeout\n"); m.toggle()
        while Guard.testCalls == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        try await Task.sleep(nanoseconds: 20_000_000)
        check("too slow: says it tries again", m.retrying && Look(m).detail.contains("Trying again")); try await settle()
        check("second try works by itself", m.state == .on && Guard.testCalls == 2 && m.problem.isEmpty && !m.retrying)
        m.turnOff(); try await settle(); Guard.testFailOnce = false; Guard.testCalls = 0
        Guard.testError = Guard.issue("DEFENSE-ERROR timeout\n"); m.toggle(); try await settle()
        check("two tries, not endless", m.state == .off && Guard.testCalls == 2 && m.problem.contains("in time") && !m.retrying)
        Guard.testError = nil
        let table = "Destination Gateway Flags Netif Expire\n0/1 100.64.0.5 UGScg utun4\ndefault 192.168.1.1 UGScg en0\n"
        check("finds the ExpressVPN tunnel", Probe.halfRoute(table) == "utun4" && Probe.halfRoute("default 192.168.1.1 UGScg en0") == nil && Probe.halfRoute("0/1 x UGSc utun233") == nil)
        func pick(_ chosen: Int, _ used: Int, _ connected: Bool, _ open: Bool, _ ports: [Int] = []) -> Int? {
            Probe.pick(chosen, used, connected: connected, open: open, listening: ports.contains, find: { ports.first })
        }
        let x = Probe.express
        check("connected ExpressVPN wins over a saved port", pick(7897, 0, true, true) == x && pick(7897, 7897, true, true, [7897]) == x && pick(0, 1080, true, true, [1080]) == x)
        check("dropped ExpressVPN is kept, so it can connect again", pick(7897, x, false, true) == x && pick(7897, x, false, false) == x && pick(0, x, false, true) == x)
        check("another VPN app never takes over by itself", pick(7897, x, false, true, [7897]) == x && pick(0, x, false, true, [1080]) == x)
        check("off and on changes to the other VPN app", pick(7897, 0, false, true, [7897]) == 7897 && pick(0, 0, false, true, [1080]) == 1080)
        check("without ExpressVPN as before", pick(7897, 7897, false, false) == 7897 && pick(0, 1080, false, false, [7890, 1080]) == 1080 && pick(0, 0, false, false) == nil)
        try Guard.turnOn(routes: [], port: x); check("root part gets a word, not a port", Guard.testPort == x && Probe.name(x) == "ExpressVPN"); try Guard.turnOff()
        check("bad port", !m.setPort("65536") && !m.setPort("x"))

        check("test passed", Model.verdict(Health(vpn: .ok(212))) == "Test passed. Your VPN works (212 ms).")
        check("test: VPN closed", Model.verdict(Health(vpn: .missing)) == "Test failed. Your VPN is closed or not connected.")
        check("test: tunnel dead", Model.verdict(Health(vpn: .ok(90), tunnel: .failed)).hasPrefix("Test failed."))

        m.problem = ""; Guard.testState = .on; m.syncState(); check("startup question", m.suggestStartup)
        m.snap.health = Health(vpn: .ok(212), tunnel: .ok(240)); m.dropOld()
        check("fresh result stays", m.snap.health.good)
        m.dropOld(now: Date().addingTimeInterval(40))
        check("hanging check is not good", !m.snap.health.good && m.history.last == 0)
        m.history = []
        m.snap.health = Health(vpn: .ok(212), tunnel: .ok(240)); m.snap.dnsSafe = true; m.exit = Exit(ip: "192.0.2.1", country: "DE")
        try shot(m, "suggest", folder); m.exit = nil
        m.answerStartup(true); check("yes opens it at startup, asked only once", m.startup && !m.suggestStartup)
        m.setStartup(false); check("not asked again", !m.suggestStartup)
        Guard.testState = .off; m.syncState(); m.prepareResume(); check("was off: stays off", m.resume == 0)
        Guard.testState = .on; m.syncState(); m.prepareResume(); check("is on: nothing to do", m.resume == 0 && m.state == .on)
        Guard.testState = .restarted; m.syncState(); m.prepareResume()
        check("was on: turns on again, also when opened by hand", m.resume == 5 && !m.startup)
        m.setStartup(true); m.prepareResume(); m.tryResume(hasNetwork: false)
        check("waits for a network after restart", m.startup && m.resume == 5 && !m.working)
        Guard.testError = Issue(Guard.message("DEFENSE-ERROR network")); Guard.testState = .off
        let start = Date(); m.tryResume(hasNetwork: true, now: start); try await settle()
        m.tryResume(hasNetwork: true, now: start.addingTimeInterval(5))
        check("does not hurry after a failed try", m.state == .off && m.resume == 4 && !m.working)
        m.prepareResume(); check("opened again after a failed try: still wants to be on", m.resume == 5)
        Guard.testError = nil; m.tryResume(hasNetwork: true, now: start.addingTimeInterval(11)); try await settle()
        check("turns on again after restart", m.state == .on && m.resume == 0 && m.problem.isEmpty)
        m.turnOff(); try await settle(); m.tryResume(hasNetwork: true, now: start.addingTimeInterval(60))
        check("stays off when the user turns it off", m.state == .off && !m.working)
        m.prepareResume(); check("turned off, opened again: stays off", m.resume == 0)
        Guard.testState = .restarted; m.syncState(); m.prepareResume(); m.turnOff(); try await settle()
        check("user can cancel the automatic start", m.resume == 0 && m.state == .off)

        // Pictures for design review.
        try animation(folder)
        m.problem = ""; m.history = (0..<40).map { [180, 220, 160, 300, 240, 900, 200][$0 % 7] }; m.history[30] = 0
        m.exit = Exit(ip: "192.0.2.1", country: "DE"); m.rates = (24_000, 1_850_000); m.snap.port = 7897
        m.snap.health = Health(vpn: .ok(212))
        try shot(m, "off", folder)
        m.testResult = Model.verdict(m.snap.health); m.page = .settings; try shot(m, "tested", folder); m.page = .home; m.testResult = nil
        m.state = .on; m.snap.health.tunnel = .ok(240); m.snap.dnsSafe = true; try shot(m, "on", folder)
        m.exit = Exit(ip: "192.0.2.1", country: "JP"); m.snap.dnsSafe = false; try shot(m, "mismatch", folder); m.snap.dnsSafe = true
        m.snap.health = Health(vpn: .missing, tunnel: .timedOut); m.exit = nil; try shot(m, "waiting", folder)
        check("VPN off reads as blocked", Look(m).title == "Protected, waiting for VPN")
        m.state = .off; m.problem = Guard.message("DEFENSE-ERROR network"); m.compare = true
        m.snap.health = Health(vpn: .timedOut, direct: .ok(90), dns: .ok(20)); try shot(m, "error", folder)
        m.problem = ""; m.state = .restarted; try shot(m, "restarted", folder)
        m.page = .direct; try shot(m, "direct", folder)
        m.page = .settings; try shot(m, "settings", folder)
    }
    /// Frames of the "Protected" animation. The last one must be the normal resting picture.
    @MainActor static func animation(_ folder: URL) throws {
        func frame(_ time: Double, _ spin: Double? = nil) -> Data {
            let on = spin == nil
            let view = VStack(spacing: 8) {
                HeroPicture(symbol: on ? "checkmark.shield.fill" : "shield.lefthalf.filled", color: on ? .green : .orange, size: 104, spin: spin, time: time)
                Text(on ? "Protected" : "Turning on…").font(.system(size: 21, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }.frame(width: 280, height: 210).background(Color(white: 0.13)).environment(\.colorScheme, .dark)
            let render = ImageRenderer(content: view); render.scale = 2
            return NSBitmapImageRep(cgImage: render.cgImage!).representation(using: .png, properties: [:])!
        }
        var all = (0..<22).map { frame(0, Double($0) / 20) }
        all += (0..<28).map { frame(Double($0) / 20) }
        for (n, data) in all.enumerated() { try data.write(to: folder.appendingPathComponent(String(format: "frame-%02d.png", n))) }
        check("shield moves, then rests", all[26] != all[30] && all.last == frame(100))
    }
    @MainActor static func shot(_ m: Model, _ name: String, _ folder: URL) throws {
        _ = NSApplication.shared
        let view = NSHostingView(rootView: Panel(m: m).background(Color(nsColor: .windowBackgroundColor)))
        view.appearance = NSAppearance(named: name == "on" || name == "direct" ? .darkAqua : .aqua)
        let size = view.fittingSize
        check("\(name) fits without scrolling (\(Int(size.height)))", size.width == 360 && (["error", "mismatch"].contains(name) ? size.height <= 760 : size.height == Panel.height))
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
