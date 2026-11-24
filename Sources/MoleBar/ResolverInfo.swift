import SwiftUI

/// DNS çözümleyici yapılandırması ve `/etc/hosts` kayıtları. Yalnızca okur, hiçbir şeyi değiştirmez.
enum ResolverInfo {
    struct Resolver: Identifiable, Equatable {
        let index: Int
        var domain: String?
        var searchDomains: [String] = []
        var nameservers: [String] = []
        var interface: String?
        var id: Int { index }

        /// Yalnızca ad sunucusu olan (mDNS ve ters bölge olmayan) kayıt işe yarar.
        var hasNameservers: Bool { !nameservers.isEmpty }
    }

    struct HostEntry: Identifiable, Equatable {
        let address: String
        let names: [String]
        var id: String { address + " " + names.joined(separator: " ") }
    }

    /// `scutil --dns` çıktısının ilk bölümünü okur. "for scoped queries" başlığından sonrası atlanır.
    static func parseResolvers(_ output: String) -> [Resolver] {
        var resolvers: [Resolver] = []
        var current: Resolver?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.contains("for scoped queries") { break }
            if line.hasPrefix("resolver #") {
                if let current { resolvers.append(current) }
                let number = line.dropFirst("resolver #".count).split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
                current = Resolver(index: number ?? resolvers.count + 1)
                continue
            }
            guard current != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("nameserver[") { current?.nameservers.append(value) }
            else if key.hasPrefix("search domain[") { current?.searchDomains.append(value) }
            else if key == "domain" { current?.domain = value }
            else if key == "if_index" { current?.interface = value.split(separator: "(").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ") ")) } }
        }
        if let current { resolvers.append(current) }
        return resolvers
    }

    private static let defaultHosts: Set<String> = ["127.0.0.1 localhost", "255.255.255.255 broadcasthost", "::1 localhost"]

    /// Yorum ve boş satırı atar. macOS'un varsayılan üç kaydı özel sayılmaz.
    static func parseHosts(_ text: String) -> [HostEntry] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2, !defaultHosts.contains(tokens.joined(separator: " ")) else { return nil }
            return HostEntry(address: tokens[0], names: Array(tokens.dropFirst()))
        }
    }

    nonisolated static func readResolvers() -> [Resolver] {
        CommandRunner.run("/usr/sbin/scutil", ["--dns"], timeout: 5).map(parseResolvers) ?? []
    }

    nonisolated static func readHosts() -> [HostEntry] {
        (try? String(contentsOfFile: "/etc/hosts", encoding: .utf8)).map(parseHosts) ?? []
    }
}

@MainActor
final class ResolverModel: ObservableObject {
    @Published private(set) var resolvers: [ResolverInfo.Resolver] = []
    @Published private(set) var hosts: [ResolverInfo.HostEntry] = []
    @Published private(set) var loaded = false

    func load() {
        Task {
            let (found, entries) = await Task.detached { (ResolverInfo.readResolvers(), ResolverInfo.readHosts()) }.value
            resolvers = found.filter(\.hasNameservers)
            hosts = entries
            loaded = true
        }
    }
}

/// Araçlar sayfasında çözümleyici ve hosts görünümü. Salt okunur.
struct ResolverCard: View {
    @StateObject private var model = ResolverModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "list.bullet.rectangle", title: "Çözümleyici ve hosts")
            Button("Yenile") { model.load() }
                .glassButton()
                .controlSize(.small)
            if model.loaded {
                if model.resolvers.isEmpty {
                    Text("Ad sunucusu bulunamadı.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.resolvers) { resolver in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: resolver.interface ?? L("Genel")).font(.caption)
                        Text(verbatim: resolver.nameservers.joined(separator: ", "))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                        if !resolver.searchDomains.isEmpty {
                            Text(L("Arama alanı: %@", resolver.searchDomains.joined(separator: ", ")))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Text("Özel hosts kayıtları").font(.caption.weight(.semibold))
                if model.hosts.isEmpty {
                    Text("Özel kayıt yok.").font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(model.hosts) { entry in
                    Text(verbatim: entry.address + "  " + entry.names.joined(separator: " "))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text("Yalnızca gösterir. MoleBar /etc/hosts dosyasını ve DNS ayarlarını değiştirmez.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .onAppear { model.load() }
    }
}
