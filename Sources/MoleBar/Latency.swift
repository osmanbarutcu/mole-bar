import SwiftUI

/// Bir `ping` turunun özeti.
struct PingStats: Equatable {
    let sent: Int
    let received: Int
    let avgMs: Double?

    var lossPercent: Double { sent == 0 ? 100 : Double(sent - received) / Double(sent) * 100 }
}

/// `ping` çıktısını ayrıştırır ve çalıştırır. Kök yetkisi gerekmez.
enum Ping {
    /// "3 packets transmitted, 3 packets received" ve "round-trip min/avg/max/stddev = a/b/c/d ms" satırlarını okur.
    static func parse(_ output: String) -> PingStats? {
        var sent: Int?
        var received: Int?
        var avg: Double?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.contains("packets transmitted") {
                let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if numbers.count >= 2 { sent = numbers[0]; received = numbers[1] }
            } else if line.contains("round-trip"), let equals = line.firstIndex(of: "=") {
                let values = line[line.index(after: equals)...]
                    .replacingOccurrences(of: "ms", with: "")
                    .split(separator: "/")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if values.count >= 2 { avg = values[1] }
            }
        }
        guard let sent, let received else { return nil }
        return PingStats(sent: sent, received: received, avgMs: avg)
    }

    /// 3 paket, 0,3 sn arayla, paket başına 1 sn bekleme. Süre dolarsa nil döner.
    nonisolated static func run(_ host: String, count: Int = 3) -> PingStats? {
        guard DNSLookup.isValidHostname(host) else { return nil }
        let arguments = ["-c", String(count), "-i", "0.3", "-W", "1000", "-n", host]
        guard let output = CommandRunner.run("/sbin/ping", arguments, timeout: 10) else { return nil }
        return parse(output)
    }
}

/// Bir hedefe ait kayan gecikme geçmişi. Değişmezdir: `appending` yeni kopya döner.
struct LatencyHistory: Equatable {
    /// 10 sn aralıkla 360 örnek = 1 saat.
    static let capacity = 360

    private(set) var samples: [PingStats] = []

    func appending(_ stats: PingStats) -> LatencyHistory {
        var copy = self
        copy.samples.append(stats)
        if copy.samples.count > Self.capacity { copy.samples.removeFirst(copy.samples.count - Self.capacity) }
        return copy
    }

    var last: PingStats? { samples.last }

    /// Geçmişteki toplam paket kaybı yüzdesi.
    var lossPercent: Double {
        let sent = samples.reduce(0) { $0 + $1.sent }
        let received = samples.reduce(0) { $0 + $1.received }
        return sent == 0 ? 0 : Double(sent - received) / Double(sent) * 100
    }

    /// Yanıt alınan turların ortalama gecikmesi (ms). Hiç yanıt yoksa nil.
    var averageMs: Double? {
        let values = samples.compactMap(\.avgMs)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Çizgi için 0–100 ölçeği. 200 ms ve üstü tavandır. Yanıtsız tur tavana yazılır.
    var graphValues: [Double] {
        samples.map { min(($0.avgMs ?? 200) / 200 * 100, 100) }
    }
}

/// Art arda yüksek paket kaybında bildirimi bir kez verir. Kayıp eşiğin altına inince yeniden kurulur.
struct LossAlert {
    /// Bu yüzde ve üstü kayıp "yüksek" sayılır.
    static let threshold = 50.0
    /// Art arda bu kadar yüksek ölçüm gerekir. Tek kötü ölçüm bildirim vermez.
    static let window = 3

    private var recent: [Double] = []
    private var fired = false

    /// Yeni ölçümü işler. Bildirim gerekiyorsa `true` döner.
    mutating func evaluate(lossPercent: Double) -> Bool {
        recent.append(lossPercent)
        if recent.count > Self.window { recent.removeFirst() }
        if lossPercent < Self.threshold { fired = false }
        guard !fired, recent.count == Self.window, recent.allSatisfy({ $0 >= Self.threshold }) else { return false }
        fired = true
        return true
    }
}

/// İzlenen hedef. `gateway` ağ geçidini, diğeri sabit bir adresi gösterir.
struct LatencyTarget: Identifiable, Equatable {
    let id: String
    let label: String
    let host: String
}

@MainActor
final class LatencyModel: ObservableObject {
    static let interval: Duration = .seconds(10)

    @Published private(set) var targets: [LatencyTarget] = []
    @Published private(set) var histories: [String: LatencyHistory] = [:]
    private var alerts: [String: LossAlert] = [:]
    private var task: Task<Void, Never>?

    /// Kart görününce başlar. Görünmeyen kart CPU harcamaz.
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func sample() async {
        let gateway = await Task.detached { NetworkDetails.map(NetworkDetails.read()).values.compactMap(\.router).first }.value
        var list: [LatencyTarget] = []
        if let gateway { list.append(LatencyTarget(id: "gateway", label: "Ağ geçidi", host: gateway)) }
        list.append(LatencyTarget(id: "cloudflare", label: "1.1.1.1", host: "1.1.1.1"))
        targets = list
        for target in list {
            let stats = await Task.detached { Ping.run(target.host) }.value
            guard !Task.isCancelled else { return }
            guard let stats else { continue }
            histories[target.id] = (histories[target.id] ?? LatencyHistory()).appending(stats)
            var alert = alerts[target.id] ?? LossAlert()
            let shouldNotify = alert.evaluate(lossPercent: stats.lossPercent)
            alerts[target.id] = alert
            if shouldNotify {
                let name = target.id == "gateway" ? L("Ağ geçidi") + " " + target.host : target.label
                DiskNotifier.post(
                    title: L("Paket kaybı yüksek"),
                    body: L("%@ hedefinde art arda %ld ölçümde %%%ld üstü paket kaybı var.", name, LossAlert.window, Int(LossAlert.threshold)),
                    id: "molebar.loss.\(target.id)")
            }
        }
    }
}

/// Araçlar sayfasında gecikme ve paket kaybı izleme. Yalnızca kart görünürken ölçer.
struct LatencyCard: View {
    @StateObject private var model = LatencyModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "waveform.path.ecg", title: "Gecikme ve paket kaybı")
            if model.targets.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Ölçülüyor...").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(model.targets) { target in
                row(target)
            }
            Text("Her 10 saniyede 3 ping gönderilir. Pencere kapanınca ölçüm durur. Son 1 saat gösterilir. Art arda 3 ölçümde %50 üstü kayıpta bildirim gelir.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .onWindowVisibility { visible in
            if visible { model.start() } else { model.stop() }
        }
    }

    private func row(_ target: LatencyTarget) -> some View {
        let history = model.histories[target.id] ?? LatencyHistory()
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: target.id == "gateway" ? L("Ağ geçidi") + " · " + target.host : target.label)
                    .font(.caption)
                Spacer()
                Text(verbatim: summary(history)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Sparkline(values: history.graphValues, color: history.lossPercent > 5 ? .orange : .green)
                .frame(height: 28)
        }
    }

    private func summary(_ history: LatencyHistory) -> String {
        guard let last = history.last else { return "-" }
        let ms = last.avgMs.map { L("%.0f ms", $0) } ?? L("yanıt yok")
        return ms + " · " + L("%%%.0f kayıp", history.lossPercent)
    }
}
