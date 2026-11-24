import SwiftUI

/// Bağlı Bluetooth cihazların pil düzeyi. `system_profiler SPBluetoothDataType -json` çıktısını okur.
enum BluetoothBattery {
    struct Device: Identifiable, Equatable {
        let name: String
        let kind: String?
        /// Pil bildirmeyen cihazda boştur. Etiket: "Ana", "Sol", "Sağ", "Kılıf".
        let levels: [Level]
        var id: String { name }
    }

    struct Level: Equatable {
        let label: String
        let percent: Int
    }

    private static let batteryKeys: [(key: String, label: String)] = [
        ("device_batteryLevelMain", "Ana"),
        ("device_batteryLevelLeft", "Sol"),
        ("device_batteryLevelRight", "Sağ"),
        ("device_batteryLevelCase", "Kılıf"),
    ]

    /// Pil metni "%100" veya "85%" gelir. Rakam dışı karakterler atılır. 0–100 dışı değer geçersizdir.
    static func percent(_ text: String) -> Int? {
        let digits = text.filter(\.isNumber)
        guard let value = Int(digits), (0...100).contains(value) else { return nil }
        return value
    }

    /// `device_connected` listesini okur. Her öğe tek anahtarlı bir sözlüktür: ad → özellikler.
    static func parse(_ data: Data) -> [Device] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var devices: [Device] = []
        for controller in controllers {
            for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                for (name, value) in entry {
                    guard let properties = value as? [String: Any] else { continue }
                    let levels = batteryKeys.compactMap { item -> Level? in
                        guard let text = properties[item.key] as? String, let value = percent(text) else { return nil }
                        return Level(label: item.label, percent: value)
                    }
                    devices.append(Device(name: name, kind: properties["device_minorType"] as? String, levels: levels))
                }
            }
        }
        return devices.sorted { $0.name < $1.name }
    }

    nonisolated static func read() -> [Device] {
        guard let output = CommandRunner.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 15) else { return [] }
        return parse(Data(output.utf8))
    }
}

@MainActor
final class BluetoothBatteryModel: ObservableObject {
    @Published private(set) var devices: [BluetoothBattery.Device] = []
    @Published private(set) var loaded = false
    @Published private(set) var running = false

    func load() {
        guard !running else { return }
        running = true
        Task {
            devices = await Task.detached { BluetoothBattery.read() }.value
            loaded = true
            running = false
        }
    }
}

/// Araçlar sayfasında Bluetooth cihaz pili. Salt okunur.
struct BluetoothBatteryCard: View {
    @StateObject private var model = BluetoothBatteryModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "headphones", title: "Bluetooth cihaz pili")
            Button("Yenile") { model.load() }
                .glassButton()
                .controlSize(.small)
                .disabled(model.running)
            if model.running {
                ProgressView().controlSize(.small)
            }
            if model.loaded && model.devices.isEmpty {
                Text("Bağlı cihaz yok.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.devices) { device in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: device.name).font(.caption)
                        if let kind = device.kind {
                            Text(verbatim: kind).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if device.levels.isEmpty {
                        Text("Pil bilgisi yok").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: device.levels.map { "\(L($0.label)) %\($0.percent)" }.joined(separator: " · "))
                            .font(.caption.monospacedDigit())
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Text("Yalnızca bağlı cihazlar listelenir. Her cihaz pil düzeyi bildirmez.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
