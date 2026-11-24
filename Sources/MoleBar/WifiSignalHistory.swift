import SwiftUI

/// Kayan Wi-Fi sinyal geçmişi. Değişmezdir: `appending` yeni kopya döner.
struct SignalHistory: Equatable {
    static let capacity = 120
    /// Bu değerden düşük sinyal zayıf sayılır. `WifiDetails.quality` "Zayıf" sınırıyla aynıdır.
    static let weakThreshold = -70

    private(set) var rssi: [Int] = []

    func appending(_ value: Int) -> SignalHistory {
        var copy = self
        copy.rssi.append(value)
        if copy.rssi.count > Self.capacity { copy.rssi.removeFirst(copy.rssi.count - Self.capacity) }
        return copy
    }

    /// Zayıf sinyal ölçümü sayısı.
    var weakCount: Int { rssi.filter { $0 < Self.weakThreshold }.count }

    var minimum: Int? { rssi.min() }

    /// Çizgi için 0–100 ölçeği. -90 dBm dip, -30 dBm tavandır.
    var graphValues: [Double] {
        rssi.map { min(max(Double($0 + 90) / 60 * 100, 0), 100) }
    }
}

@MainActor
final class WifiSignalModel: ObservableObject {
    static let interval: Duration = .seconds(5)

    @Published private(set) var history = SignalHistory()
    @Published private(set) var current: WifiInfo?
    @Published private(set) var sampled = false
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                let info = await Task.detached { WifiDetails.read() }.value
                guard let self, !Task.isCancelled else { return }
                current = info
                sampled = true
                if let info { history = history.appending(info.rssi) }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// Araçlar sayfasında Wi-Fi sinyal geçmişi. Yalnızca kart görünürken ölçer.
struct WifiSignalCard: View {
    @StateObject private var model = WifiSignalModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "wifi", title: "Wi-Fi sinyal geçmişi")
            if model.sampled && model.current == nil {
                Text("Wi-Fi bağlı değil.").font(.caption).foregroundStyle(.secondary)
            }
            if let current = model.current {
                Text(verbatim: current.summary).font(.caption).fixedSize(horizontal: false, vertical: true)
                Sparkline(values: model.history.graphValues, color: model.history.weakCount > 0 ? .orange : .green)
                    .frame(height: 36)
                Text(L("En düşük %ld dBm · %ld zayıf ölçüm", model.history.minimum ?? current.rssi, model.history.weakCount))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Her 5 saniyede bir ölçülür. Kart kapanınca ölçüm durur. -70 dBm'den düşük sinyal zayıf sayılır.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .onWindowVisibility { visible in
            if visible { model.start() } else { model.stop() }
        }
    }
}
