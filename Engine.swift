import Foundation

enum Engine {
    static let support = "/Library/Application Support/Defense"
    static let tools = "/Library/PrivilegedHelperTools/com.hamed.Defense"
    enum ProxyKind: String { case socks, http }

    /// The direct list in the simple form that defense-root.sh checks and accepts.
    static func entries(_ routes: [Route]) -> [String] {
        routes.filter(\.enabled).map {
            switch $0.kind {
            case .suffix: return "suffix:" + $0.value
            case .exact: return "exact:" + $0.value
            case .network: return "network:" + $0.value
            case .country: return "country:" + $0.value
            case .local: return "local:private"
            }
        }
    }
}

enum GuardState: Equatable { case off, on, broken, restarted }

/// Talks to defense-root.sh. macOS asks for the password once, to install it.
enum Guard {
    static let marker = "/var/run/com.hamed.Defense.mode"

    static var state: GuardState {
        #if TEST_GUARD
        return testState
        #else
        let files = FileManager.default
        guard files.fileExists(atPath: marker) else {
            // macOS clears /var/run at boot, but our DNS setting is still in place.
            return files.fileExists(atPath: Engine.support + "/active") ? .restarted : .off
        }
        let text = try? String(contentsOfFile: marker, encoding: .utf8)
        return text?.trimmingCharacters(in: .whitespacesAndNewlines) == "On" ? .on : .broken
        #endif
    }

    /// True when this exact version already has permission, so no password is needed.
    static var ready: Bool {
        #if TEST_GUARD
        return testReady
        #else
        guard let mine = Bundle.main.url(forResource: "version", withExtension: nil).flatMap({ try? Data(contentsOf: $0) }),
              let installed = FileManager.default.contents(atPath: Engine.tools + "/version") else { return false }
        return mine == installed
        #endif
    }

    static func turnOn(routes: [Route], port: Int) throws { try change(["on", port == Probe.express ? "system" : String(port)] + Engine.entries(routes), expect: "On") }
    static func turnOff() throws { try change(["off"], expect: "Off") }
    static func forget() throws { if ready { try change(["forget"], expect: "Forgotten") } }

    private static func code(_ output: String) -> String? {
        output.components(separatedBy: .newlines).last { $0.hasPrefix("DEFENSE-ERROR ") }.map { String($0.dropFirst(14)) }
    }
    /// These come from a busy moment, for example while a VPN app changes the network.
    static func issue(_ output: String) -> Issue {
        Issue(message(output), again: ["timeout", "busy", "engine", "interface", "route", "dns"].contains(code(output)))
    }
    static func message(_ output: String) -> String {
        let code = code(output), undone = " Nothing was changed."
        switch code {
        case "timeout": return "Your Mac did not answer in time. If two VPN apps are open, close one of them and try again." + undone
        case "network": return "No normal network found. Check Wi-Fi, and turn off TUN mode or any other full VPN." + undone
        case "list", "config": return "One entry in the Direct list was not accepted." + undone
        case "firewall": return "macOS did not accept the firewall rules." + undone
        case "engine", "interface", "route", "dns", "files": return "The tunnel could not start (\(code!))." + undone
        case "setup": return "Could not save the permission on this Mac." + undone
        case "on": return "Turn Defense off first."
        case "busy": return "Another change is still running. Try again in a few seconds."
        case "cleanup": return "Could not remove the old settings fully. Press Turn off again."
        default: return "Something went wrong and the change did not finish."
        }
    }

    #if TEST_GUARD
    static var testState = GuardState.off
    static var testReady = false
    static var testError: Issue?
    static var testFailOnce = false
    static var testCalls = 0
    static var testPort = 0
    private static func change(_ args: [String], expect: String) throws {
        testReady = true
        testCalls += 1
        if let testError { if testFailOnce { self.testError = nil }; throw testError }
        if args[0] == "on" { testPort = Int(args[1]) ?? Probe.express }
        testState = args[0] == "on" ? .on : .off
    }
    #else
    private static func change(_ args: [String], expect: String) throws {
        func answered(_ text: String) -> Bool { text.contains("DEFENSE-ERROR ") || has(text, expect) }
        func quiet() -> String { Probe.run("/usr/bin/sudo", ["-n", Engine.tools + "/defense-root.sh"] + args).1 }
        let resources = Bundle.main.resourceURL!.path

        var output = ready ? quiet() : ""
        if !answered(output) {
            let setup = try password(["setup", NSUserName(), resources])
            guard has(setup, "Ready") else { throw Issue(message(setup)) }
            output = quiet()
        }
        // Turning off must always be possible, even if macOS refuses the saved permission.
        if !answered(output) && args == ["off"] { output = try password(args) }
        guard has(output, expect) else { throw issue(output) }
    }
    private static func has(_ text: String, _ line: String) -> Bool { text.components(separatedBy: .newlines).contains(line) }

    private static func password(_ args: [String]) throws -> String {
        let script = Bundle.main.resourceURL!.appendingPathComponent("defense-root.sh").path
        let quoted = (["/bin/bash", "-p", script] + args).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // Always exit 0 so that a non-zero status can only mean the password window was cancelled.
        let command = quoted.joined(separator: " ") + " 2>/dev/null || true"
        let prompt = "Defense needs your permission once. It will not ask again."
        let apple = "on run argv\n do shell script (item 1 of argv) with prompt \"\(prompt)\" with administrator privileges without altering line endings\nend run"
        let (status, output) = Probe.run("/usr/bin/osascript", ["-e", apple, command])
        guard status == 0 else { throw Issue("Cancelled. Nothing was changed.") }
        return output
    }
    #endif
}
