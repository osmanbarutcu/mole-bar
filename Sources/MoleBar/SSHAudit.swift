import SwiftUI

/// `~/.ssh` denetimi. `authorized_keys` anahtar türlerini ve özel anahtar dosya izinlerini okur. Hiçbir dosyayı değiştirmez.
enum SSHAudit {
    enum Risk: Equatable {
        case ok, weak
    }

    struct AuthorizedKey: Identifiable, Equatable {
        let line: Int
        let type: String
        let bits: Int?
        let comment: String
        var id: Int { line }

        /// DSA her zaman zayıftır. RSA 2048 bitin altında zayıftır.
        var risk: Risk {
            if type == "ssh-dss" { return .weak }
            if type == "ssh-rsa", let bits, bits < 2048 { return .weak }
            return .ok
        }
    }

    struct PrivateKey: Identifiable, Equatable {
        let name: String
        let mode: Int
        var id: String { name }
        /// Dosya sahibi dışında okunabiliyorsa OpenSSH anahtarı reddeder.
        var tooOpen: Bool { mode & 0o077 != 0 }
    }

    private static let keyTypes: Set<String> = [
        "ssh-rsa", "ssh-dss", "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
        "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com",
    ]

    /// Anahtar blobu: her alan 4 bayt uzunluk ve veridir. RSA için sırayla tür, e, n gelir.
    static func rsaBits(fromBase64 text: String) -> Int? {
        guard let blob = Data(base64Encoded: text) else { return nil }
        var fields: [Data] = []
        var offset = 0
        while offset + 4 <= blob.count, fields.count < 3 {
            let length = blob[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            offset += 4
            guard length >= 0, offset + length <= blob.count else { return nil }
            fields.append(blob[offset..<offset + length])
            offset += length
        }
        guard fields.count == 3 else { return nil }
        let modulus = fields[2].drop { $0 == 0 }
        guard let first = modulus.first else { return nil }
        return (modulus.count - 1) * 8 + (8 - first.leadingZeroBitCount)
    }

    /// Her satır "[seçenekler] tür anahtar [yorum]" biçimindedir. Yorum ve boş satır atlanır.
    /// Seçenekler (ör. `command="..."`) türden önce gelebilir, bu yüzden tür belirteci aranır.
    static func parseAuthorized(_ text: String) -> [AuthorizedKey] {
        var keys: [AuthorizedKey] = []
        for (offset, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let tokens = line.split(separator: " ").map(String.init)
            guard let typeIndex = tokens.firstIndex(where: keyTypes.contains), typeIndex + 1 < tokens.count else { continue }
            let type = tokens[typeIndex]
            let bits = type == "ssh-rsa" ? rsaBits(fromBase64: tokens[typeIndex + 1]) : nil
            let comment = tokens.dropFirst(typeIndex + 2).joined(separator: " ")
            keys.append(AuthorizedKey(line: offset + 1, type: type, bits: bits, comment: comment))
        }
        return keys
    }

    /// `id_` ile başlayan ve `.pub` olmayan dosyalar özel anahtar sayılır.
    static func isPrivateKeyName(_ name: String) -> Bool {
        name.hasPrefix("id_") && !name.hasSuffix(".pub")
    }

    nonisolated static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser)
        -> (authorized: [AuthorizedKey], privateKeys: [PrivateKey]) {
        let directory = home.appendingPathComponent(".ssh")
        let authorizedText = (try? String(contentsOf: directory.appendingPathComponent("authorized_keys"), encoding: .utf8)) ?? ""
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let privateKeys = names.filter(isPrivateKeyName).sorted().compactMap { name -> PrivateKey? in
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            guard let mode = attributes?[.posixPermissions] as? Int else { return nil }
            return PrivateKey(name: name, mode: mode)
        }
        return (parseAuthorized(authorizedText), privateKeys)
    }
}

@MainActor
final class SSHAuditModel: ObservableObject {
    @Published private(set) var authorized: [SSHAudit.AuthorizedKey] = []
    @Published private(set) var privateKeys: [SSHAudit.PrivateKey] = []
    @Published private(set) var loaded = false

    func load() {
        Task {
            let result = await Task.detached { SSHAudit.read() }.value
            authorized = result.authorized
            privateKeys = result.privateKeys
            loaded = true
        }
    }
}

/// Araçlar sayfasında SSH anahtar denetimi. Salt okunur.
struct SSHAuditCard: View {
    @StateObject private var model = SSHAuditModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "key", title: "SSH denetimi")
            Button("Denetle") { model.load() }
                .glassButton()
                .controlSize(.small)
            if model.loaded {
                if model.authorized.isEmpty && model.privateKeys.isEmpty {
                    Text("SSH anahtarı bulunamadı.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.authorized) { key in
                    row(symbol: key.risk == .weak ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        color: key.risk == .weak ? .orange : .green,
                        text: L("authorized_keys satır %ld: %@", key.line, label(key)),
                        detail: key.comment)
                }
                ForEach(model.privateKeys) { key in
                    row(symbol: key.tooOpen ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        color: key.tooOpen ? .orange : .green,
                        text: key.name,
                        detail: key.tooOpen ? L("İzin %@. 600 olmalı.", String(key.mode, radix: 8)) : L("İzin 600"))
                }
            }
            Text("Zayıf: DSA ve 2048 bitten kısa RSA. Yalnızca gösterir. MoleBar anahtarları değiştirmez.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private func label(_ key: SSHAudit.AuthorizedKey) -> String {
        key.bits.map { "\(key.type) (\($0) bit)" } ?? key.type
    }

    private func row(symbol: String, color: Color, text: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).font(.caption)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: text).font(.caption).textSelection(.enabled)
                if !detail.isEmpty { Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
