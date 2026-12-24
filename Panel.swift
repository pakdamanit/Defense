import SwiftUI
import AppKit

/// One place decides how each state looks and reads.
@MainActor struct Look {
    let title, detail, symbol, button: String
    let color: Color
    let menuColor: NSColor

    init(_ m: Model) {
        switch m.work {
        case .on, .off:
            title = m.work == .on ? "Turning on…" : "Turning off…"
            detail = m.retrying ? "The first try did not work. Trying again…" : m.ready ? "This takes a few seconds." : "macOS asks for your password. This is only for the first time."
            (symbol, button, color, menuColor) = ("shield.lefthalf.filled", "Please wait…", .orange, .systemOrange)
            return
        case .apply, nil: break // a list change keeps the normal picture, so nothing flickers
        }
        let h = m.snap.health
        switch m.state {
        case .on where !h.hasNetwork:
            (title, detail) = ("Protected, no Internet", "Your Mac is not connected to a network. Check Wi-Fi or cable.")
            (symbol, button, color, menuColor) = ("exclamationmark.shield.fill", "Turn off Defense", .orange, .systemOrange)
        case .on where h.vpn.bar == 0 && m.appliedPort == Probe.express:
            (title, detail) = ("Protected, waiting for VPN", "ExpressVPN is not connected, so your traffic is blocked. To use another VPN app, turn Defense off and on.")
            (symbol, button, color, menuColor) = ("lock.shield.fill", "Turn off Defense", .orange, .systemOrange)
        case .on where h.vpn.bar == 0:
            (title, detail) = ("Protected, waiting for VPN", "The VPN does not answer, so your traffic is blocked. It works again by itself when the VPN connects.")
            (symbol, button, color, menuColor) = ("lock.shield.fill", "Turn off Defense", .orange, .systemOrange)
        case .on where h.tunnel.bar == 0:
            (title, detail) = ("Protected, connecting", "The VPN works. The tunnel needs a few seconds. If this stays, turn Defense off and on.")
            (symbol, button, color, menuColor) = ("exclamationmark.shield.fill", "Turn off Defense", .orange, .systemOrange)
        case .on:
            (title, detail) = ("Protected", "Everything goes through your VPN. If it drops, traffic stops.")
            (symbol, button, color, menuColor) = ("checkmark.shield.fill", "Turn off Defense", .green, .systemGreen)
        case .off:
            (title, detail) = ("Not protected", "If your VPN drops, sites can see your real IP.")
            (symbol, button, color, menuColor) = ("shield.slash", "Turn on Defense", .secondary, .secondaryLabelColor)
        case .restarted where m.resume > 0:
            (title, detail) = ("Off after restart", "Defense turns on again by itself when your Mac has a network.")
            (symbol, button, color, menuColor) = ("exclamationmark.shield", "Turn on now", .orange, .systemOrange)
        case .restarted:
            (title, detail) = ("Off after restart", "Your Mac restarted, so protection stopped. Turn it on again.")
            (symbol, button, color, menuColor) = ("exclamationmark.shield", "Turn on Defense", .orange, .systemOrange)
        case .broken:
            (title, detail) = ("Needs attention", "The firewall or tunnel is not complete. If this stays, turn off to restore your network.")
            (symbol, button, color, menuColor) = ("exclamationmark.shield", "Turn off and restore", .red, .systemRed)
        }
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    static let height: CGFloat = 640
    @State private var draft = ""
    @State private var port = ""
    @State private var portNotice = ""

    var body: some View {
        VStack(spacing: 14) {
            Picker("", selection: $m.page) {
                ForEach(Model.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            switch m.page {
            case .home: home
            case .direct: direct.frame(height: Panel.height - 70) // only a long list scrolls
            case .settings: settings
            }
        }
        .padding(16).frame(width: 360, alignment: .top).frame(minHeight: Panel.height, alignment: .top)
        .background(alignment: .top) { // a soft light in the color of the state
            if m.page == .home {
                LinearGradient(colors: [Look(m).color.opacity(0.16), .clear], startPoint: .top, endPoint: .bottom).frame(height: 260)
            }
        }
        .fixedSize(horizontal: false, vertical: true) // messages make the panel taller, never scroll
        .onAppear { port = m.manualPort == 0 ? "" : String(m.manualPort) }
    }

    // MARK: Home

    var home: some View {
        let look = Look(m)
        let size: CGFloat = m.problem.isEmpty && !m.suggestStartup && !m.asksOff ? 104 : 56 // leave room for messages
        let busy = m.work == .on || m.work == .off
        return VStack(spacing: 12) {
            VStack(spacing: 8) {
                Hero(look: look, size: size, busy: busy, protectedAt: m.protectedAt).padding(.top, 4).zIndex(-1) // the rings stay behind the text
                Text(look.title).font(.system(size: 21, weight: .bold, design: .rounded))
                Text(look.detail).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 34, alignment: .top) // the button must not jump between states
            }
            if m.asksOff {
                note("Your VPN is not connected. If you turn Defense off, sites can see your real IP.", "exclamationmark.triangle.fill", .orange)
                HStack {
                    Button("Turn off anyway") { m.turnOff() }
                    Spacer(minLength: 0)
                    Button("Keep Defense on") { m.keepOn() }.buttonStyle(.borderedProminent)
                }
            }
            else { Button(look.button) { m.toggle() }
                .buttonStyle(MainButton(color: busy || m.state == .on ? nil : m.state == .broken ? .red : MainButton.green))
                .disabled(m.working) }
            if m.state == .restarted && !m.working {
                Button("Keep it off and restore my DNS") { m.turnOff() }.buttonStyle(.link)
            }
            if !m.ready && m.state == .off && !m.working && m.problem.isEmpty {
                Text("macOS asks for your password once, only the first time.").font(.caption).foregroundStyle(.secondary)
            }
            if !m.problem.isEmpty { problem }
            if m.suggestStartup && !m.asksOff {
                HStack(spacing: 8) {
                    Text("Open Defense at startup?").font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                    Button("Not now") { m.answerStartup(false) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Button("Yes") { m.answerStartup(true) }
                }.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .help("After a restart, Defense opens when you log in and goes back to how it was, on or off.")
            }
            connection
            Spacer(minLength: 0)
        }
    }

    var connection: some View {
        let h = m.snap.health
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle().fill(h.vpn == .untested ? Color.secondary : h.good ? .green : h.vpn.bar > 0 ? .yellow : .red).frame(width: 8, height: 8)
                Text(h.summary).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Bars(samples: m.history).frame(height: 46).accessibilityLabel("VPN response time history")
            row("VPN response", h.vpn.label, h.vpn, icon: "speedometer")
            if m.compare && m.state == .off {
                row("Internet without VPN", h.direct.label, h.direct, icon: "wifi")
                row("DNS", h.dns.label, h.dns, icon: "text.magnifyingglass")
            }
            row("Traffic now", "↓ \(Traffic.format(m.rates?.down))   ↑ \(Traffic.format(m.rates?.up))", icon: "arrow.up.arrow.down")
            Divider()
            identity
        }.card()
    }

    @ViewBuilder var identity: some View {
        if let exit = m.exit {
            let fits = Exit.matches(country: exit.country, zone: .autoupdatingCurrent)
            row("Sites see you in", (exit.flag + " " + exit.countryName).trimmingCharacters(in: .whitespaces), exit.country == "IR" ? .failed : nil, icon: "globe")
            HStack(spacing: 6) {
                label("Your public IP", "number")
                Spacer()
                Text(exit.ip).monospacedDigit().lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(exit.ip)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(exit.ip, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy").accessibilityLabel("Copy public IP")
            }.font(.callout)
            row("Time zone", fits ? "Matches" : "Does not match", color: fits ? .green : .orange, icon: "clock")
                .help("Sites can read your Mac's time zone. It should fit the country they see.")
            if !fits {
                hint("Your Mac is set to \(TimeZone.autoupdatingCurrent.identifier), so sites can guess that you use a VPN.")
                Button("Open Date & Time settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
                }.buttonStyle(.link).font(.caption)
            }
        } else { row("Sites see you in", "—", icon: "globe"); row("Your public IP", "—", icon: "number"); row("Time zone", "—", icon: "clock") }
        dnsPrivacy
    }
    /// The firewall blocks outside DNS either way. A changed setting only means that names may not open.
    @ViewBuilder var dnsPrivacy: some View {
        let safe = m.snap.dnsSafe
        row("DNS privacy", m.state != .on ? "Not protected" : safe == nil ? "—" : safe! ? "Safe" : "Changed",
            color: m.state != .on ? .secondary : safe == nil ? .primary : safe! ? .green : .orange, icon: "lock")
            .help("DNS turns site names into addresses. Safe means your Internet provider cannot see which sites you open. Sites on your Direct list are not hidden.")
        if m.state == .on && safe == false {
            hint("Another app changed your Mac's DNS, so sites may not open. Turn Defense off and on to fix it.")
        }
    }
    func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    func row(_ title: String, _ value: String, _ reading: Reading? = nil, color: Color = .primary, icon: String) -> some View {
        HStack {
            label(title, icon)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(reading.map { $0.bar < 0 ? Color.secondary : Color(nsColor: latencyColor($0.bar)) } ?? color)
        }.font(.callout).accessibilityElement(children: .combine)
    }
    func label(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption).foregroundStyle(.tertiary).frame(width: 15).accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
        }
    }
    func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(9).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
    }
    /// After a failed list change the old list stays active, so offer another try.
    var problem: some View {
        VStack(alignment: .trailing, spacing: 6) {
            note(m.problem, "exclamationmark.triangle.fill", .orange)
            if m.needsApply && !m.working { Button("Try the new list again") { m.apply() }.buttonStyle(.link) }
        }
    }

    // MARK: Direct list

    var direct: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These skip the VPN while Defense is on. They can see your real IP.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(".ir, example.com or 1.2.3.0/24", text: $draft).textFieldStyle(.roundedBorder).onSubmit(add)
                Button("Add", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !m.routeNotice.isEmpty { note(m.routeNotice, "exclamationmark.triangle.fill", .orange) }
            if !m.problem.isEmpty { problem }
            else if m.needsApply {
                HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Updating…").font(.callout).foregroundStyle(.secondary) }
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(m.routes) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1).truncationMode(.middle).help(item.value)
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { m.save(m.routes.filter { $0.id != item.id }) } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove").accessibilityLabel("Remove \(item.title)")
                            Toggle("", isOn: Binding(get: { item.enabled }, set: { on in
                                m.save(m.routes.map { var r = $0; if r.id == item.id { r.enabled = on }; return r })
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel(item.title)
                        }.padding(.horizontal, 10).padding(.vertical, 7).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Button("Paste a list") { m.add(NSPasteboard.general.string(forType: .string) ?? "") }
                .help("One address per line, or V2Ray routing rules")
        }
    }
    func add() { if m.add(draft) { draft = "" } }

    // MARK: Settings

    var settings: some View {
        VStack(spacing: 12) {
            options
            Spacer(minLength: 0)
            HStack {
                Text(m.state == .on ? "Protection stays on after you quit." : "").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit app") { NSApp.terminate(nil) }
            }
        }
    }
    var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Open at startup").font(.headline)
                    Spacer()
                    Toggle("", isOn: Binding(get: { m.startup }, set: { m.setStartup($0) })).labelsHidden()
                        .toggleStyle(.switch).controlSize(.small).accessibilityLabel("Open at startup")
                }
                Text(m.startupNotice.isEmpty ? "After a restart, Defense opens when you log in and goes back to how it was, on or off." : m.startupNotice)
                    .font(.caption).foregroundStyle(m.startupNotice.isEmpty ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
            }.card()
            VStack(alignment: .leading, spacing: 7) {
                Text("VPN app port").font(.headline)
                HStack {
                    TextField(m.snap.port.map { "Automatic (\(Probe.name($0)))" } ?? "Automatic", text: $port).textFieldStyle(.roundedBorder).onSubmit(savePort)
                    Button("Save", action: savePort)
                }
                Text(portNotice.isEmpty ? "Leave empty to find it automatically. ExpressVPN needs no port." : portNotice).font(.caption).foregroundStyle(.secondary)
            }.card()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Connection test").font(.headline)
                    Spacer()
                    if m.testing { ProgressView().controlSize(.small) }
                    Button("Test VPN") { m.test() }.disabled(m.testing || m.working)
                        .help("Checks now if your VPN really reaches the Internet")
                }
                Text(m.testing ? "Testing your VPN…" : m.testResult ?? "Checks now if your VPN reaches the Internet.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(m.testing || m.testResult == nil ? Color.secondary : m.testResult!.hasPrefix("Test passed") ? .green : .red)
                Divider()
                HStack {
                    Text("Compare with Internet without VPN").font(.callout)
                    Spacer()
                    Toggle("", isOn: Binding(get: { m.compare }, set: { m.setCompare($0) })).labelsHidden()
                        .toggleStyle(.switch).controlSize(.small).accessibilityLabel("Compare with Internet without VPN")
                }
                Text("Shows if a problem is your Internet or your VPN. Apple sees your real IP. Only runs while Defense is off.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.card()
            VStack(alignment: .leading, spacing: 5) {
                Text("Good to know").font(.headline)
                Text("• Keep TUN mode off in your VPN app. ExpressVPN is fine.\n• Sites your VPN app itself sends direct are not blocked.\n• VPN cannot connect? Keep Defense on. Add your VPN server's name to the Direct list.\n• After a restart, nothing is blocked until Defense is on.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.card()
            if m.ready && m.state == .off && !m.working {
                Button("Remove Defense's saved permission") { m.forget() }.buttonStyle(.link).font(.caption)
                    .help("Defense will ask for your password again next time.")
            }
        }
    }
    func savePort() {
        portNotice = m.setPort(port.trimmingCharacters(in: .whitespaces)) ? "Saved." : "Enter a number from 1 to 65535."
    }
}

private extension View {
    func card() -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)))
    }
}

private struct MainButton: ButtonStyle {
    static let green = Color(red: 0.10, green: 0.56, blue: 0.29)
    let color: Color? // nil is the quiet look, so "Turn off" does not call for a click
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        configuration.label.font(.headline).foregroundStyle(color == nil ? Color.primary : .white)
            .frame(maxWidth: .infinity).frame(height: 42)
            .background(color.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(.primary.opacity(0.09)), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(color == nil ? 0.12 : 0)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}
