import SwiftUI

/// Bağlantıyı üç adımda denetler: ağ geçidi, DNS, internet. Internet adımı captive portal'ı da ayırt eder.
enum ConnectionHealth {
    enum Internet: Equatable {
        case online, captivePortal, offline
    }

    struct Report: Equatable {
        let gateway: Bool?
        let dns: Bool
        let internet: Internet

        /// İlk bozuk adım sorunu anlatır. Ağ geçidi bilinmiyorsa (nil) o adım atlanır.
        var diagnosis: String {
            if gateway == false { return L("Ağ geçidine ulaşılamıyor. Wi-Fi veya kabloyu denetleyin.") }
            if !dns { return L("DNS çalışmıyor. Başka bir DNS sunucusu deneyin.") }
            switch internet {
            case .online: return L("Bağlantı sağlıklı.")
            case .captivePortal: return L("Giriş sayfası bekleniyor. Tarayıcıda ağa giriş yapın.")
            case .offline: return L("Ağ ve DNS çalışıyor ama internete çıkılamıyor.")
            }
        }

        var isHealthy: Bool { gateway != false && dns && internet == .online }
    }

    /// Apple'ın bağlantı sayfası "Success" başlığını döner. Yönlendirme veya başka gövde, ağın girişi engellediğini gösterir.
    static func classify(statusCode: Int, body: String) -> Internet {
        if statusCode == 200, body.contains("<TITLE>Success</TITLE>") { return .online }
        return .captivePortal
    }

    /// `dig +short` çıktısında `;` ile başlamayan dolu bir satır varsa sunucu yanıt vermiştir. Zaman aşımı `;;` ile başlar.
    static func digAnswered(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && !text.hasPrefix(";")
        }
    }

    /// `dig` yerel önbelleği atlayıp ad sunucusuna sorar. Yoksa `dscacheutil` yedeği kullanılır, o önbellekten yanıtlayabilir.
    nonisolated static func dnsWorks() -> Bool {
        if let output = CommandRunner.run("/usr/bin/dig", ["+time=2", "+tries=1", "+short", "apple.com"], timeout: 6) {
            return digAnswered(output)
        }
        return DNSLookup.lookup("apple.com").map { !$0.isEmpty } ?? false
    }

    /// Yönlendirmeyi izlemez, böylece captive portal yönlendirmesi görünür kalır.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// `captive.apple.com` adresine bir GET gönderir. Yanıt yoksa `.offline` döner.
    nonisolated static func checkInternet() async -> Internet {
        guard let url = URL(string: "http://captive.apple.com/hotspot-detect.html") else { return .offline }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { return .offline }
            return classify(statusCode: http.statusCode, body: String(decoding: data, as: UTF8.self))
        } catch {
            return .offline
        }
    }

    nonisolated static func run() async -> Report {
        let router = NetworkDetails.map(NetworkDetails.read()).values.compactMap(\.router).first
        let gateway = router.map { Ping.run($0, count: 2).map { $0.received > 0 } ?? false }
        let dns = dnsWorks()
        return Report(gateway: gateway, dns: dns, internet: await checkInternet())
    }
}

@MainActor
final class ConnectionHealthModel: ObservableObject {
    @Published private(set) var report: ConnectionHealth.Report?
    @Published private(set) var running = false

    func run() {
        guard !running else { return }
        running = true
        Task {
            report = await Task.detached { await ConnectionHealth.run() }.value
            running = false
        }
    }
}

/// Araçlar sayfasında bağlantı sağlığı. Yalnızca düğmeyle başlar.
struct ConnectionHealthCard: View {
    @StateObject private var model = ConnectionHealthModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "checkmark.shield", title: "Bağlantı sağlığı")
            Button("Denetle") { model.run() }
                .glassButton()
                .controlSize(.small)
                .disabled(model.running)
            if model.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Denetleniyor...").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let report = model.report {
                step(L("Ağ geçidi"), ok: report.gateway)
                step("DNS", ok: report.dns)
                step(L("İnternet"), ok: report.internet == .online ? true : report.internet == .offline ? false : nil,
                     detail: report.internet == .captivePortal ? L("Giriş sayfası") : nil)
                Text(verbatim: report.diagnosis).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Text("Ağ geçidine ping atar, apple.com'u önbelleksiz çözer ve captive.apple.com adresine bir istek gönderir.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private func step(_ title: String, ok: Bool?, detail: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok == true ? "checkmark.circle.fill" : ok == false ? "xmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(ok == true ? Color.green : ok == false ? Color.red : Color.orange)
            Text(verbatim: title).font(.caption)
            if let detail { Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}
