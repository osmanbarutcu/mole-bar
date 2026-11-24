import SwiftUI

/// `traceroute` atlama listesi. Kök yetkisi gerekmez.
enum Traceroute {
    struct Hop: Identifiable, Equatable {
        let number: Int
        let address: String?
        let ms: Double?
        var id: Int { number }
    }

    /// " 1  10.0.0.1  6.1 ms" ve " 4  *" satırlarını okur. Atlama başına birden çok sonda varsa ilk adres ve ms ortalaması alınır.
    static func parse(_ output: String) -> [Hop] {
        var hops: [Hop] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let tokens = line.split(separator: " ")
            guard let first = tokens.first, let number = Int(first) else { continue }
            var address: String?
            var times: [Double] = []
            var index = 1
            while index < tokens.count {
                let token = String(tokens[index])
                if token == "ms" {
                    index += 1
                    continue
                }
                if let value = Double(token), index + 1 < tokens.count, tokens[index + 1] == "ms" {
                    times.append(value)
                } else if token != "*", address == nil, token.contains(".") || token.contains(":") {
                    address = token
                }
                index += 1
            }
            let average = times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
            hops.append(Hop(number: number, address: address, ms: average))
        }
        return hops
    }

    /// En çok 15 atlama, atlama başına 1 sonda, sonda başına 2 sn bekleme. Komut yoksa veya ad geçersizse nil döner.
    nonisolated static func run(_ host: String) -> [Hop]? {
        guard DNSLookup.isValidHostname(host) else { return nil }
        let arguments = ["-n", "-m", "15", "-q", "1", "-w", "2", host]
        guard let output = CommandRunner.run("/usr/sbin/traceroute", arguments, timeout: 45) else { return nil }
        return parse(output)
    }
}

@MainActor
final class TracerouteModel: ObservableObject {
    enum State: Equatable {
        case idle, running, invalid, failed
        case result([Traceroute.Hop])
    }

    @Published var host = ""
    @Published private(set) var state: State = .idle

    func run() {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DNSLookup.isValidHostname(name) else { state = .invalid; return }
        guard state != .running else { return }
        state = .running
        Task {
            let hops = await Task.detached { Traceroute.run(name) }.value
            state = hops.map { $0.isEmpty ? .failed : .result($0) } ?? .failed
        }
    }
}

/// Araçlar sayfasında rota izleme.
struct TracerouteCard: View {
    @StateObject private var model = TracerouteModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "point.topleft.down.to.point.bottomright.curvepath", title: "Rota izleme")
            HStack(spacing: 8) {
                TextField("alan.adi.com", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .autocorrectionDisabled()
                    .onSubmit { model.run() }
                Button("İzle") { model.run() }
                    .glassButton()
                    .controlSize(.small)
                    .disabled(model.state == .running)
            }
            stateView
            Text("En çok 15 atlama gösterilir. İzleme 30 saniyeye kadar sürebilir.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    @ViewBuilder
    private var stateView: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("İzleniyor...").font(.caption).foregroundStyle(.secondary)
            }
        case .invalid:
            Text("Geçersiz alan adı. Harf, rakam, tire ve nokta kullanın.").font(.caption).foregroundStyle(.secondary)
        case .failed:
            Text("İzleme çalışmadı.").font(.caption).foregroundStyle(.secondary)
        case .result(let hops):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(hops) { hop in
                    HStack(spacing: 8) {
                        Text(verbatim: String(hop.number)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .trailing)
                        Text(verbatim: hop.address ?? "*").font(.caption.monospacedDigit()).textSelection(.enabled)
                        Spacer()
                        if let ms = hop.ms {
                            Text(L("%.1f ms", ms)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
