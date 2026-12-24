import Foundation
import Darwin

struct Issue: LocalizedError {
    var errorDescription: String?
    var again = false // a second try may work
    init(_ text: String, again: Bool = false) { errorDescription = text; self.again = again }
}

struct Route: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case suffix = "DOMAIN-SUFFIX", exact = "DOMAIN", network = "IP-CIDR", country = "GEOIP", local = "PRIVATE"
    }
    let kind: Kind
    let value: String
    var enabled = true
    var id: String { kind.rawValue + "," + value }
    var title: String {
        switch kind {
        case .suffix: return "*." + value
        case .country: return "All sites hosted in Iran"
        case .local: return "Home and office network"
        default: return value
        }
    }
    var detail: String {
        switch kind {
        case .suffix: return "Domain and all its subdomains"
        case .exact: return "This domain only"
        case .network: return "IP address"
        case .country: return "By IP address"
        case .local: return "Printer, router, NAS"
        }
    }

    static func parse(_ text: String, as kind: Kind = .suffix) throws -> Route {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var type = kind
        if s.hasPrefix("domain:") { type = .suffix; s.removeFirst(7) }
        else if s.hasPrefix("full:") { type = .exact; s.removeFirst(5) }
        else if s.hasPrefix("geoip:") { type = .country; s.removeFirst(6) }
        else if s.contains(":") || s.contains("/") || (!s.isEmpty && s.allSatisfy({ $0.isNumber || $0 == "." })) { type = .network }
        switch type {
        case .suffix, .exact:
            if type == .suffix {
                if s.hasPrefix("*.") { s.removeFirst(2) } else if s.hasPrefix(".") { s.removeFirst() }
            }
            if s.hasSuffix(".") { s.removeLast() }
            let labels = s.split(separator: ".", omittingEmptySubsequences: false)
            guard !s.isEmpty, s.utf8.count <= 253, labels.allSatisfy({
                (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-" &&
                $0.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            }) else { throw Issue("Use a hostname like .ir or example.org, without a URL or port.") }
        case .country:
            if s == "private" { return Route(kind: .local, value: "private") }
            s = s.uppercased()
            guard Locale.Region.isoRegions.contains(Locale.Region(s)), s.utf8.count == 2 else { throw Issue("Enter a two-letter country code such as IR.") }
            guard s == "IR" else { throw Issue("Only Iran (IR) has a country list in this version.") }
        case .local: s = "private"
        case .network:
            let parts = s.components(separatedBy: "/")
            let v6 = s.contains(":")
            let family = v6 ? AF_INET6 : AF_INET
            let bits = v6 ? 128 : 32
            let prefix = parts.count == 1 ? bits : Int(parts[1]) ?? -1
            var bytes = [UInt8](repeating: 0, count: bits / 8)
            guard parts.count <= 2, (1...bits).contains(prefix), inet_pton(family, parts[0], &bytes) == 1 else {
                throw Issue("Invalid IP or prefix. A default route is not allowed.")
            }
            for index in prefix..<bits where bytes[index / 8] & (128 >> (index % 8)) != 0 {
                throw Issue("Use the network address for this prefix, or enter a single IP.")
            }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(family, &bytes, &buf, socklen_t(buf.count)) != nil else { throw Issue("Invalid IP.") }
            s = String(cString: buf) + "/\(prefix)"
        }
        return Route(kind: type, value: s)
    }

    static func read(_ raw: String, kind: Kind = .suffix) throws -> [Route] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var routes: [Route] = []
        if text.hasPrefix("{") {
            guard let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any],
                  let rules = ((obj["routing"] as? [String:Any]) ?? obj)["rules"] as? [[String:Any]] else { throw Issue("Expected V2Ray routing.rules.") }
            for rule in rules where rule["outboundTag"] as? String == "direct" {
                let keys = Set(rule.keys)
                guard keys.isSubset(of: ["domain","ip","type","outboundTag"]), (rule["domain"] == nil) != (rule["ip"] == nil),
                      rule["type"] as? String == "field" else { throw Issue("Conditional or combined V2Ray rules cannot safely be simplified.") }
                if let domains = rule["domain"] as? [String] {
                    for d in domains {
                        guard d.hasPrefix("domain:") || d.hasPrefix("full:") else { throw Issue("Use domain: or full: syntax.") }
                        routes.append(try parse(d))
                    }
                } else if let ips = rule["ip"] as? [String] {
                    for i in ips { routes.append(try parse(i, as: .network)) }
                } else { throw Issue("Invalid V2Ray rule.") }
            }
        } else {
            for line in text.components(separatedBy: .newlines) {
                var s = line.trimmingCharacters(in: .whitespaces)
                if s.isEmpty || s.hasPrefix("#") || ["rules:","prepend:","append: []","delete: []"].contains(s) { continue }
                if s.hasPrefix("- ") { s.removeFirst(2) }
                s = s.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
                let cols = s.components(separatedBy: ",")
                if cols.count == 1 { routes.append(try parse(s, as: kind)); continue }
                if cols.last != "DIRECT" && !cols.contains("DIRECT") { throw Issue("Only DIRECT rules can be imported.") }
                let key = cols[0] == "IP-CIDR6" ? "IP-CIDR" : cols[0]
                guard let k = Kind(rawValue: key), cols.count == 3 || (cols.count == 4 && cols.last == "no-resolve"),
                      cols[2] == "DIRECT" else { throw Issue("This rule type is not supported.") }
                routes.append(try parse(cols[1], as: k))
            }
        }
        guard !routes.isEmpty else { throw Issue("No direct routes found.") }
        return routes
    }
}
