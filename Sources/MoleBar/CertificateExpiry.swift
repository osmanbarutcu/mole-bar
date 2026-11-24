import Security
import SwiftUI

/// Anahtar zincirindeki sertifikaların son kullanma tarihi. Salt okunur. Sertifika silinmez.
enum CertificateExpiry {
    enum Status: Equatable {
        case expired, expiringSoon, valid
    }

    struct Item: Identifiable, Equatable {
        let name: String
        let notAfter: Date
        /// CA sertifikası (ara veya kök). Süresi dolmuş Apple ara sertifikaları gürültü yaratır.
        let isCA: Bool
        var id: String { name + String(notAfter.timeIntervalSince1970) }
    }

    /// Süresi dolmuş: geçmiş tarih. Yakında: 30 gün içinde.
    static let warningDays = 30

    static func status(notAfter: Date, now: Date) -> Status {
        if notAfter <= now { return .expired }
        let limit = now.addingTimeInterval(TimeInterval(warningDays) * 86_400)
        return notAfter <= limit ? .expiringSoon : .valid
    }

    /// Geçerli olanlar ve CA sertifikaları düşer. Önce en eski (en çok gecikmiş) sertifika gelir.
    static func attention(_ items: [Item], now: Date) -> [Item] {
        items.filter { !$0.isCA && status(notAfter: $0.notAfter, now: now) != .valid }.sorted { $0.notAfter < $1.notAfter }
    }

    /// Süresi dolmuş veya dolmak üzere olan ama listeden atlanan CA sertifikası sayısı.
    static func skippedCA(_ items: [Item], now: Date) -> Int {
        items.filter { $0.isCA && status(notAfter: $0.notAfter, now: now) != .valid }.count
    }

    /// Temel kısıtlar kaydında "Certificate Authority" satırı "Yes" ise CA sertifikasıdır.
    nonisolated static func isCA(_ certificate: SecCertificate) -> Bool {
        let oid = kSecOIDBasicConstraints
        guard let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [CFString: Any],
              let entry = values[oid] as? [CFString: Any],
              let rows = entry[kSecPropertyKeyValue] as? [[CFString: Any]] else { return false }
        return rows.contains { row in
            (row[kSecPropertyKeyLabel] as? String) == "Certificate Authority"
                && ((row[kSecPropertyKeyValue] as? String) == "Yes" || (row[kSecPropertyKeyValue] as? Bool) == true)
        }
    }

    /// Kalan gün. Geçmişte ise negatif.
    static func daysLeft(_ notAfter: Date, now: Date) -> Int {
        Int((notAfter.timeIntervalSince(now) / 86_400).rounded(.down))
    }

    /// Kullanıcı ve sistem anahtar zincirindeki sertifikaları okur. Parola istemez, çünkü sertifika açık veridir.
    nonisolated static func read() -> [Item] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let certificates = result as? [SecCertificate] else { return [] }
        let oid = kSecOIDX509V1ValidityNotAfter
        return certificates.compactMap { certificate in
            guard let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [CFString: Any],
                  let entry = values[oid] as? [CFString: Any],
                  let seconds = entry[kSecPropertyKeyValue] as? NSNumber else { return nil }
            let name = SecCertificateCopySubjectSummary(certificate) as String? ?? "?"
            return Item(name: name, notAfter: Date(timeIntervalSinceReferenceDate: seconds.doubleValue), isCA: isCA(certificate))
        }
    }
}

@MainActor
final class CertificateExpiryModel: ObservableObject {
    @Published private(set) var items: [CertificateExpiry.Item] = []
    @Published private(set) var total = 0
    @Published private(set) var skippedCA = 0
    @Published private(set) var loaded = false

    func load() {
        Task {
            let all = await Task.detached { CertificateExpiry.read() }.value
            total = all.count
            items = CertificateExpiry.attention(all, now: .now)
            skippedCA = CertificateExpiry.skippedCA(all, now: .now)
            loaded = true
        }
    }
}

/// Araçlar sayfasında sertifika son kullanma denetimi. Salt okunur.
struct CertificateExpiryCard: View {
    @StateObject private var model = CertificateExpiryModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "doc.badge.clock", title: "Sertifika son kullanma")
            Button("Denetle") { model.load() }
                .glassButton()
                .controlSize(.small)
            if model.loaded {
                if model.items.isEmpty {
                    Text(L("%ld sertifika denetlendi. Süresi dolan veya 30 gün içinde dolacak yok.", model.total))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.items) { item in
                    let days = CertificateExpiry.daysLeft(item.notAfter, now: .now)
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: days < 0 ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(days < 0 ? Color.red : Color.orange).font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                            Text(days < 0 ? L("%ld gün önce doldu", -days) : L("%ld gün sonra dolacak", days))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if model.loaded && model.skippedCA > 0 {
                Text(L("%ld süresi dolmuş CA (ara/kök) sertifikası atlandı.", model.skippedCA))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text("Kullanıcı ve sistem anahtar zincirine bakar. Yalnızca gösterir. MoleBar sertifika silmez.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
