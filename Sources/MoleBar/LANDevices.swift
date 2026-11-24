import Darwin
import SwiftUI

/// Yerel ağda yakın zamanda görülen cihazlar. `arp -a` tablosunu okur. Ağı taramaz, paket göndermez.
enum LANDevices {
    struct Device: Identifiable, Equatable {
        let address: String
        let mac: String
        let name: String?
        let interface: String
        var id: String { address + mac }
    }

    /// "ad (10.0.0.5) at c:dc:7e:e4:a6:4c on en0 ifscope [ethernet]" satırlarını okur.
    /// Eksik kayıt, yayın (ff:ff:...) ve çok noktaya yayın (224-239) adresleri atlanır. MAC iki haneye tamamlanır.
    static func parse(_ output: String) -> [Device] {
        var devices: [Device] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), open < close,
                  let atRange = line.range(of: " at "), let onRange = line.range(of: " on ") else { continue }
            let address = String(line[line.index(after: open)..<close])
            let macText = line[atRange.upperBound...].split(separator: " ").first.map(String.init) ?? ""
            guard macText != "(incomplete)", !isMulticast(address) else { continue }
            let octets = macText.split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }
            guard octets.count == 6, octets != Array(repeating: "ff", count: 6) else { continue }
            let rawName = line[..<open].trimmingCharacters(in: .whitespaces)
            let interface = line[onRange.upperBound...].split(separator: " ").first.map(String.init) ?? ""
            devices.append(Device(address: address, mac: octets.joined(separator: ":").uppercased(),
                                  name: rawName == "?" || rawName.isEmpty ? nil : rawName,
                                  interface: interface))
        }
        return devices.sorted { sortKey($0.address).lexicographicallyPrecedes(sortKey($1.address)) }
    }

    private static func isMulticast(_ address: String) -> Bool {
        guard let first = address.split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return (224...239).contains(first)
    }

    /// "10.0.0.9" adresi "10.0.0.10" adresinden önce gelsin diye sayısal anahtar.
    private static func sortKey(_ address: String) -> [Int] {
        address.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Adı olmayan cihazlara `names` içindeki adı verir. Yeni dizi döner, girdi değişmez. Mevcut ad korunur.
    static func applying(names: [String: String], to devices: [Device]) -> [Device] {
        devices.map { device in
            guard device.name == nil, let name = names[device.address] else { return device }
            return Device(address: device.address, mac: device.mac, name: name, interface: device.interface)
        }
    }

    /// Sondaki noktayı atar. Boş ad veya adresin kendisi ad sayılmaz.
    static func cleanHostname(_ raw: String, address: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if name.hasSuffix(".") { name.removeLast() }
        return name.isEmpty || name == address ? nil : name
    }

    /// `getnameinfo` ile ters DNS. Geçersiz IPv4 adresinde nil döner. Engelleyicidir, süresi `resolveNames` ile sınırlanır.
    /// `.local` adları için macOS mDNS'e sorar. Bu, Yerel Ağ iznini tetikler.
    nonisolated static func reverseName(for address: String) -> String? {
        var socket = sockaddr_in()
        socket.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        socket.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, address, &socket.sin_addr) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &socket) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard status == 0 else { return nil }
        return cleanHostname(String(cString: buffer), address: address)
    }

    private final class NameBox: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String: String] = [:]
        func set(_ address: String, _ name: String) { lock.lock(); names[address] = name; lock.unlock() }
        func snapshot() -> [String: String] { lock.lock(); defer { lock.unlock() }; return names }
    }

    /// Adresleri eşzamanlı çözer ve `timeout` sn sonra o ana kadar gelenleri döner. Geç kalan sorgular arkada biter, sonuç atılır.
    nonisolated static func resolveNames(for addresses: [String], timeout: TimeInterval = 4) -> [String: String] {
        let box = NameBox()
        let group = DispatchGroup()
        for address in addresses {
            DispatchQueue.global().async(group: group) {
                if let name = reverseName(for: address) { box.set(address, name) }
            }
        }
        _ = group.wait(timeout: .now() + timeout)
        return box.snapshot()
    }

    /// Önce `arp -an` ile adreslere bakar, sonra adsız cihazlara ters DNS ile ad arar. En çok 64 cihaz çözülür.
    nonisolated static func read() -> [Device] {
        let devices = CommandRunner.run("/usr/sbin/arp", ["-an"], timeout: 5).map(parse) ?? []
        let missing = devices.filter { $0.name == nil }.prefix(64).map(\.address)
        return applying(names: resolveNames(for: Array(missing)), to: devices)
    }
}

@MainActor
final class LANDevicesModel: ObservableObject {
    @Published private(set) var devices: [LANDevices.Device] = []
    @Published private(set) var loaded = false
    @Published private(set) var running = false

    func load() {
        guard !running else { return }
        running = true
        Task {
            devices = await Task.detached { LANDevices.read() }.value
            loaded = true
            running = false
        }
    }
}

/// Araçlar sayfasında yerel ağ cihazları. Salt okunur.
struct LANDevicesCard: View {
    @StateObject private var model = LANDevicesModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "network", title: "Yerel ağ cihazları", trailing: model.loaded ? "\(model.devices.count)" : "")
            Button("Listele") { model.load() }
                .glassButton()
                .controlSize(.small)
                .disabled(model.running)
            if model.loaded && model.devices.isEmpty {
                Text("Kayıt bulunamadı.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.devices) { device in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: device.name.map { "\($0) · \(device.address)" } ?? device.address)
                        .font(.caption.monospacedDigit()).textSelection(.enabled)
                    Text(verbatim: "\(device.mac) · \(device.interface)")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text("Liste, Mac'in yakın zamanda konuştuğu cihazları gösterir (arp tablosu). Ağı taramaz. Sessiz cihazlar görünmeyebilir. Adlar için ters DNS sorgusu yapılır. macOS Yerel Ağ izni isteyebilir.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
