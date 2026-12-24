import SwiftUI
import AppKit

@MainActor final class Model: ObservableObject {
    enum Page: String, CaseIterable { case home = "Home", direct = "Direct list", settings = "Settings" }

    @Published var page = Page.home
    @Published var state = Guard.state
    enum Work { case on, off, apply }
    @Published private(set) var work: Work?
    var working: Bool { work != nil }
    @Published private(set) var retrying = false
    static var retryDelay: UInt64 = 2_000_000_000
    @Published private(set) var ready = Guard.ready
    @Published var problem = ""
    @Published var snap = Snapshot()
    @Published var history = [Int]()
    @Published var rates: (up: Double, down: Double)?
    @Published var exit: Exit?
    @Published var routes = [Route]()
    @Published var routeNotice = ""
    @Published var compare = UserDefaults.standard.bool(forKey: "comparePaths")
    @Published var manualPort = UserDefaults.standard.integer(forKey: "port")
    /// The list and port that the running tunnel was started with.
    @Published private(set) var applied = UserDefaults.standard.string(forKey: "applied") ?? ""
    private(set) var appliedPort = UserDefaults.standard.integer(forKey: "appliedPort")
    private var applyLater: Task<Void, Never>?

    @Published private(set) var startup = Startup.enabled
    @Published private(set) var startupNotice = ""
    @Published private var startupAnswered = UserDefaults.standard.bool(forKey: "startupAnswered")
    /// Offered when the user turns protection on, until they answer once.
    var suggestStartup: Bool { !startup && !startupAnswered && problem.isEmpty && (work == .on || work != .off && state == .on) }
    /// Tries left to turn protection on again after a Mac restart.
    @Published private(set) var resume = 0
    private var resumeAt = Date.distantPast
    /// Starts the short shield animation.
    @Published private(set) var protectedAt: Date?

    @Published var testing = false
    @Published var testResult: String?

    var onChange: (() -> Void)?
    var onDone: (() -> Void)? // after a change the user asked for
    var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Defense")
    private var sampling = false
    private var sampledAt = Date()
    private var followed = 0
    private var timer: Timer?
    private var exitCheckedAt = Date.distantPast
    private var routeURL: URL { folder.appendingPathComponent("direct-routes.json") }

    init() {
        if let data = try? Data(contentsOf: routeURL) {
            if let saved = try? JSONDecoder().decode([Route].self, from: data) { routes = saved }
            else { routeNotice = "Could not read the saved list." }
        } else {
            routes = (try? Route.read("domain:ir\ngeoip:ir\ngeoip:private")) ?? []
        }
    }

    // MARK: Protection

    var signature: String {
        "\(manualPort);" + routes.filter(\.enabled).map(\.id).sorted().joined(separator: ";")
    }
    var needsApply: Bool { state == .on && applied != signature }

    /// Without a working VPN, one stray click on "Turn off" would show the real IP. So ask first.
    @Published private(set) var asksOff = false
    func toggle() {
        stopResume()
        if state == .off || state == .restarted { return change(.on) }
        if state == .on && snap.health.vpn.bar <= 0 { asksOff = true; return }
        change(.off)
    }
    func keepOn() { asksOff = false }
    func apply() { if state == .on { change(.apply) } }
    func turnOff() { stopResume(); change(.off) }
    func forget() {
        do { try Guard.forget(); problem = "" } catch { problem = error.localizedDescription }
        ready = Guard.ready
    }

    func setStartup(_ on: Bool) {
        do { try Startup.set(on); startupNotice = "" } catch { startupNotice = error.localizedDescription }
        startup = Startup.enabled
    }
    func answerStartup(_ yes: Bool) {
        startupAnswered = true
        UserDefaults.standard.set(true, forKey: "startupAnswered")
        if yes { setStartup(true); problem = startupNotice }
    }
    /// Protection was on when the Mac restarted, so turn it on again. Never opens the password window.
    /// "resuming" remembers this when the tries fail and the app is opened again later.
    func prepareResume() {
        guard ready, state == .restarted || state == .off && UserDefaults.standard.bool(forKey: "resuming") else { return }
        resume = 5
        UserDefaults.standard.set(true, forKey: "resuming")
    }
    private func stopResume() { resume = 0; UserDefaults.standard.removeObject(forKey: "resuming") }
    func tryResume(hasNetwork: Bool, now: Date = Date()) {
        guard resume > 0, hasNetwork, !working, now >= resumeAt else { return }
        // A failed try cleans up fully, so the state is then "off" and not "restarted".
        guard ready, state == .restarted || state == .off else { resume = 0; return }
        resume -= 1
        resumeAt = now.addingTimeInterval(10)
        change(.on, quiet: true)
    }

    /// Edits become active by themselves. The short wait joins several quick edits into one change.
    private func applySoon() {
        applyLater?.cancel()
        guard needsApply else { return }
        applyLater = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled && needsApply { apply() }
        }
    }

    private func change(_ next: Work, port wanted: Int? = nil, quiet: Bool = false) {
        guard work == nil else { return }
        work = next
        asksOff = false
        testResult = nil
        problem = ""
        onChange?()
        let routes = routes, chosen = manualPort, last = appliedPort, signature = signature
        Task {
            do {
                // A closed VPN app is fine: Defense blocks now and waits at the port the app used before.
                func attempt() async throws -> Int {
                    try await Task.detached(priority: .userInitiated) { () -> Int in
                        guard next != .off else { try Guard.turnOff(); return 0 }
                        let port = wanted ?? Probe.pick(chosen: chosen, used: next == .apply ? last : 0) ?? (last > 0 ? last : Probe.usualPorts[0])
                        try Guard.turnOn(routes: routes, port: port)
                        return port
                    }.value
                }
                let port: Int
                do { port = try await attempt() }
                catch let issue as Issue where issue.again && next != .off {
                    retrying = true // once, not forever
                    try? await Task.sleep(nanoseconds: Model.retryDelay)
                    port = try await attempt()
                }
                if next != .off {
                    followed = 0
                    applied = signature
                    appliedPort = port
                    UserDefaults.standard.set(signature, forKey: "applied")
                    UserDefaults.standard.set(port, forKey: "appliedPort")
                }
            } catch { problem = error.localizedDescription }
            state = Guard.state
            if state == .on { stopResume() }
            ready = Guard.ready
            work = nil
            retrying = false
            if state != .on { protectedAt = nil } else if next == .on { protectedAt = Date() }
            exitCheckedAt = .distantPast
            snap.health.tunnel = .untested
            if next != .apply { snap.dnsSafe = nil }
            onChange?()
            if next != .apply && !quiet { onDone?() }
            if self.signature != signature { applySoon() } // edited while the change was running
            #if !TEST_GUARD
            refresh()
            #endif
        }
    }

    // MARK: Monitoring

    func start() {
        prepareResume()
        refresh() // first turns protection back on, if it was on
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 0.5
    }
    func refresh() {
        guard !working else { return }
        syncState()
        // Do not wait for the slow connection check.
        if resume > 0 { tryResume(hasNetwork: Probe.primaryInterface() != nil) }
        guard !working else { return }
        guard !sampling else { return dropOld() }
        sampling = true
        sampledAt = Date()
        let chosen = manualPort, compare = compare, used = state == .on ? appliedPort : 0
        Task {
            let value = await Task.detached(priority: .utility) {
                Probe.sample(port: chosen, used: used, compare: compare)
            }.value
            sampling = false
            guard !working, chosen == manualPort, compare == self.compare else { return }
            rates = value.interface == snap.interface ? value.traffic?.rates(since: snap.traffic) : nil
            snap = value
            history = Array((history + [value.health.bar]).suffix(40))
            onChange?()
            updateExit()
            follow(value.port)
            tryResume(hasNetwork: value.interface != nil)
        }
    }
    /// A check that hangs must not leave an old "Connection is good" on the screen. A normal one ends within 30 seconds.
    func dropOld(now: Date = Date()) {
        guard now.timeIntervalSince(sampledAt) > 35, snap.health.vpn != .timedOut else { return }
        snap.health = Health(vpn: .timedOut)
        rates = nil
        exit = nil
        history = Array((history + [0]).suffix(40))
        onChange?()
    }
    /// The VPN app came back on another port, or another VPN app was opened.
    private func follow(_ port: Int?) {
        guard state == .on, ready, let port, port != appliedPort, port != followed else { return }
        followed = port // one try per port, so a failure cannot repeat forever
        change(.apply, port: port)
    }
    /// The "Test VPN" button: a fresh check now, with a clear answer.
    func test() {
        guard !testing, !working else { return }
        testing = true
        testResult = nil
        Task {
            while sampling { try? await Task.sleep(nanoseconds: 100_000_000) } // let the normal check finish first
            exitCheckedAt = .distantPast
            refresh()
            while sampling { try? await Task.sleep(nanoseconds: 100_000_000) }
            testing = false
            let result = Model.verdict(snap.health)
            testResult = result
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !testing && testResult == result { testResult = nil }
        }
    }
    static func verdict(_ h: Health) -> String {
        if let ms = h.vpn.value, h.tunnel.bar != 0, !h.partial { return "Test passed. Your VPN works (\(ms) ms)." }
        return "Test failed. " + h.summary
    }
    func syncState() {
        let now = Guard.state
        guard state != now else { return }
        if state == .on && now == .off { problem = "Defense was turned off by something outside this window." }
        else if now == .on { problem = "" }
        if now != .on { asksOff = false }
        state = now
        onChange?()
    }
    private func updateExit() {
        guard snap.health.vpn.bar > 0, let port = snap.port else { exit = nil; return }
        guard Date().timeIntervalSince(exitCheckedAt) > 60 else { return }
        exitCheckedAt = Date()
        Task { exit = await Task.detached(priority: .utility) { Probe.exit(port) }.value }
    }
    func setCompare(_ on: Bool) {
        compare = on
        UserDefaults.standard.set(on, forKey: "comparePaths")
        refresh()
    }
    @discardableResult func setPort(_ text: String) -> Bool {
        let port = text.isEmpty ? 0 : Int(text) ?? -1
        guard text.isEmpty || (1...65535).contains(port) else { return false }
        manualPort = port
        UserDefaults.standard.set(port, forKey: "port")
        history = []
        refresh()
        applySoon()
        return true
    }

    // MARK: Direct list

    func save(_ items: [Route]) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: routeURL, options: .atomic)
            routes = items
            routeNotice = ""
            applySoon()
        } catch { routeNotice = error.localizedDescription }
    }
    @discardableResult func add(_ text: String) -> Bool {
        do {
            var next = routes
            for item in try Route.read(text) {
                if let i = next.firstIndex(where: { $0.id == item.id }) { next[i].enabled = true }
                else { next.insert(item, at: 0) }
            }
            save(next)
            return true
        } catch { routeNotice = error.localizedDescription; return false }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let model = Model()
    let pop = NSPopover()
    var item: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: 56)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let host = NSHostingController(rootView: Panel(m: model))
        host.sizingOptions = .preferredContentSize // the panel follows its content
        pop.contentViewController = host
        pop.behavior = .transient
        model.onChange = { [weak self] in self?.icon() }
        // The password window closes the panel. Bring it back so the result is visible.
        model.onDone = { [weak self] in if let self, !self.pop.isShown { self.toggle() } }
        icon()
        model.start()
        // Opened by macOS at login: stay quietly in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.toggle() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !pop.isShown { toggle() }
        return true
    }
    @objc func clicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { return toggle() }
        model.syncState()
        let menu = NSMenu()
        let change = NSMenuItem(title: Look(model).button, action: model.working ? nil : #selector(changeState), keyEquivalent: "")
        for entry in [change, .separator(), NSMenuItem(title: "Open Defense", action: #selector(toggle), keyEquivalent: ""),
                      NSMenuItem(title: "Quit app", action: #selector(quit), keyEquivalent: "q")] {
            entry.target = self
            menu.addItem(entry)
        }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }
    @objc func changeState() {
        model.toggle()
        if model.asksOff && !pop.isShown { toggle() }
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func toggle() {
        guard let button = item.button else { return }
        if pop.isShown { pop.performClose(nil); return }
        model.syncState()
        NSApp.activate(ignoringOtherApps: true)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }
    func icon() {
        let look = Look(model), history = model.history
        let image = NSImage(size: NSSize(width: 52, height: 18), flipped: false) { _ in
            NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [look.menuColor]))?
                .draw(in: NSRect(x: 0, y: 1, width: 15, height: 16))
            drawBars(history, 10, NSRect(x: 19, y: 2, width: 32, height: 14), 0.8)
            return true
        }
        item.button?.image = image
        item.button?.toolTip = "Defense: \(look.title). \(model.snap.health.summary)"
    }
}

#if !TEST_GUARD
@main struct Start {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Delegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
