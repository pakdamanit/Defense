import Foundation
import AppKit
import Darwin
import SystemConfiguration

struct Snapshot {
    var port: Int?
    var interface: String?
    var health = Health()
    var traffic: Traffic?
    var dnsSafe: Bool? // only known while protection is on
}

/// What a website can learn from the connection.
struct Exit: Equatable {
    let ip: String
    let country: String
    var countryName: String { Locale(identifier: "en_US").localizedString(forRegionCode: country) ?? country }

    /// "DE" becomes the German flag. Codes such as T1 (Tor) have no flag.
    var flag: String {
        guard country.count == 2, country.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else { return "" }
        return String(String.UnicodeScalarView(country.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
    }

    static func parse(_ text: String) -> Exit? {
        var values = [String:String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { values[pair[0]] = pair[1] }
        }
        guard let ip = values["ip"], let country = values["loc"], country.count == 2 else { return nil }
        return Exit(ip: ip, country: country)
    }
    /// Countries that use a time zone, from the list that ships with macOS.
    static func countries(of zone: String, table: String) -> Set<String> {
        for line in table.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let columns = line.split(separator: "\t")
            if columns.count >= 3, columns[2] == zone { return Set(columns[0].split(separator: ",").map(String.init)) }
        }
        return []
    }
    static let table = (try? String(contentsOfFile: "/usr/share/zoneinfo/zone1970.tab", encoding: .utf8))
        ?? (try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)) ?? ""
    /// Compares clocks, so Amsterdam and Berlin count as the same.
    static func matches(country: String, zone: TimeZone, table: String = Exit.table, now: Date = Date()) -> Bool {
        if countries(of: zone.identifier, table: table).contains(country) { return true }
        return table.split(whereSeparator: \.isNewline).contains { line in
            let columns = line.split(separator: "\t")
            guard !line.hasPrefix("#"), columns.count >= 3, columns[0].split(separator: ",").contains(Substring(country)),
                  let other = TimeZone(identifier: String(columns[2])) else { return false }
            return other.secondsFromGMT(for: now) == zone.secondsFromGMT(for: now)
        }
    }
}

enum Probe {
    static func run(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch { return (-1, "") }
    }

    /// The physical network in use. Stays the same while the Defense tunnel is up.
    static func primaryInterface() -> String? {
        let store = SCDynamicStoreCreate(nil, "Defense" as CFString, nil, nil)
        let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String:Any]
        return value?["PrimaryInterface"] as? String
    }

    static let tunnelDNS = "172.30.90.2" // TUN_DNS in defense-root.sh
    /// The servers macOS asks for site names, first one first.
    static func dnsServers() -> [String] {
        let store = SCDynamicStoreCreate(nil, "Defense" as CFString, nil, nil)
        let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String:Any]
        return value?["ServerAddresses"] as? [String] ?? []
    }

    static func listening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    /// ExpressVPN has no local port. This number, which no port can have, stands for it.
    static let express = 65536
    private static let expressApp = "/Applications/ExpressVPN.app"
    static func name(_ port: Int) -> String { port == express ? "ExpressVPN" : String(port) }

    /// ExpressVPN's own tunnel, or nil while it is disconnected. Same rule as find_system in defense-root.sh.
    static func expressTunnel() -> String? {
        guard FileManager.default.fileExists(atPath: expressApp) else { return nil }
        return halfRoute(run("/usr/sbin/netstat", ["-rnf", "inet"]).1)
    }
    static func halfRoute(_ table: String) -> String? {
        for line in table.split(whereSeparator: \.isNewline) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            if columns.count >= 4, columns[0] == "0/1", columns[3].hasPrefix("utun"), columns[3] != "utun233" { return String(columns[3]) }
        }
        return nil
    }
    static var expressOpen: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.express.vpn").isEmpty }
    /// The VPN is there. It may still not reach the Internet.
    static func present(_ port: Int) -> Bool { port == express ? expressTunnel() != nil : listening(port) }
    /// curl options that send a request through the VPN itself. Nil when the VPN is not there.
    static func options(_ port: Int, _ kind: Engine.ProxyKind?) -> [String]? {
        if port == express { return expressTunnel().map { ["--noproxy", "*", "-4", "--interface", $0] } }
        return (kind ?? proxyKind(port)).map { ["--noproxy", "", "--proxy", scheme($0) + "://127.0.0.1:\(port)"] }
    }

    static let usualPorts = [7897, 7890, 10808, 1080, 1087, 2080, 10809]
    /// Which VPN to go through. "chosen" is the port from Settings, "used" the one of the running tunnel, 0 for none.
    /// A connected ExpressVPN comes first, because it carries the whole Mac, other VPN apps too.
    /// A running tunnel never leaves it by itself. Otherwise ExpressVPN could not connect again after a short drop,
    /// and another app that is open without a VPN connection would show the real IP.
    static func pick(chosen: Int, used: Int) -> Int? {
        pick(chosen, used, connected: expressTunnel() != nil, open: expressOpen, listening: listening, find: findPort)
    }
    static func pick(_ chosen: Int, _ used: Int, connected: Bool, open: Bool, listening: (Int) -> Bool, find: () -> Int?) -> Int? {
        if connected || used == express { return express }
        if chosen > 0 && listening(chosen) { return chosen }
        if chosen > 0 { return open ? express : chosen }
        if used > 0 && listening(used) { return used }
        return find() ?? (open ? express : nil)
    }
    /// Any VPN app works as long as it opens a local proxy port.
    static func findPort() -> Int? {
        let settings = SCDynamicStoreCopyProxies(nil) as? [String:Any] ?? [:]
        for key in ["SOCKS", "HTTPS"] where settings[key + "Enable"] as? Int == 1 {
            if ["127.0.0.1", "localhost"].contains(settings[key + "Proxy"] as? String ?? ""),
               let port = settings[key + "Port"] as? Int, (1...65535).contains(port), listening(port) { return port }
        }
        return usualPorts.first(where: listening)
    }

    static func traffic(_ interface: String?) -> Traffic? {
        guard let interface else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var item = list
        while let entry = item {
            defer { item = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name) == interface,
                  entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let raw = entry.pointee.ifa_data else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            return Traffic(up: Int64(data.ifi_obytes), down: Int64(data.ifi_ibytes), time: ProcessInfo.processInfo.systemUptime)
        }
        return nil
    }

    static func sample(port chosen: Int, used: Int, compare: Bool) -> Snapshot {
        var s = Snapshot()
        s.port = pick(chosen: chosen, used: used)
        s.interface = primaryInterface()
        s.traffic = traffic(s.interface)
        let state = Guard.state
        s.health = check(port: s.port, interface: s.interface, state: state, compare: compare)
        if state == .on, let first = dnsServers().first { s.dnsSafe = first == tunnelDNS || insideTunnel(first) }
        return s
    }

    /// ExpressVPN sets its own name server, which is only reached inside its tunnel. That is safe too.
    static func insideTunnel(_ address: String) -> Bool {
        run("/sbin/route", ["-n", "get", address]).1.contains("interface: utun")
    }

    static func exit(_ port: Int) -> Exit? {
        guard let way = options(port, nil) else { return nil }
        let (code, text) = run("/usr/bin/curl", ["-q"] + way + ["--max-time", "8", "-s", "https://www.cloudflare.com/cdn-cgi/trace"])
        return code == 0 ? Exit.parse(text) : nil
    }
}
