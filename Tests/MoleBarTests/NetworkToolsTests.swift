import Foundation
import Testing
@testable import MoleBar

struct PingTests {
    @Test func parsesSuccessfulRun() {
        let output = """
        --- 1.1.1.1 ping statistics ---
        3 packets transmitted, 3 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 12.727/17.058/20.127/3.150 ms
        """
        #expect(Ping.parse(output) == PingStats(sent: 3, received: 3, avgMs: 17.058))
    }

    @Test func parsesTotalLossWithoutRoundTripLine() {
        let output = "2 packets transmitted, 0 packets received, 100.0% packet loss"
        let stats = Ping.parse(output)
        #expect(stats == PingStats(sent: 2, received: 0, avgMs: nil))
        #expect(stats?.lossPercent == 100)
    }

    @Test func returnsNilForGarbage() {
        #expect(Ping.parse("ping: cannot resolve x: Unknown host") == nil)
    }

    @Test func rejectsOptionLikeHost() {
        #expect(Ping.run("-c1") == nil)
    }
}

struct LatencyHistoryTests {
    @Test func capsAtCapacityAndKeepsNewest() {
        var history = LatencyHistory()
        for index in 0..<(LatencyHistory.capacity + 5) {
            history = history.appending(PingStats(sent: 1, received: 1, avgMs: Double(index)))
        }
        #expect(history.samples.count == LatencyHistory.capacity)
        #expect(history.last?.avgMs == Double(LatencyHistory.capacity + 4))
    }

    @Test func appendingDoesNotMutateOriginal() {
        let empty = LatencyHistory()
        _ = empty.appending(PingStats(sent: 3, received: 3, avgMs: 10))
        #expect(empty.samples.isEmpty)
    }

    @Test func aggregatesLossAndAverage() {
        let history = LatencyHistory()
            .appending(PingStats(sent: 3, received: 3, avgMs: 10))
            .appending(PingStats(sent: 3, received: 0, avgMs: nil))
        #expect(history.lossPercent == 50)
        #expect(history.averageMs == 10)
    }

    @Test func graphCapsAndMarksNoReply() {
        let history = LatencyHistory()
            .appending(PingStats(sent: 3, received: 3, avgMs: 100))
            .appending(PingStats(sent: 3, received: 3, avgMs: 900))
            .appending(PingStats(sent: 3, received: 0, avgMs: nil))
        #expect(history.graphValues == [50, 100, 100])
    }

    @Test func emptyHistoryHasNoAverage() {
        #expect(LatencyHistory().averageMs == nil)
        #expect(LatencyHistory().lossPercent == 0)
    }
}

struct ConnectionHealthTests {
    @Test func successPageMeansOnline() {
        let body = "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>"
        #expect(ConnectionHealth.classify(statusCode: 200, body: body) == .online)
    }

    @Test func redirectOrOtherBodyMeansCaptivePortal() {
        #expect(ConnectionHealth.classify(statusCode: 302, body: "") == .captivePortal)
        #expect(ConnectionHealth.classify(statusCode: 200, body: "<html>Login</html>") == .captivePortal)
    }

    @Test func diagnosisNamesFirstBrokenStep() {
        typealias Report = ConnectionHealth.Report
        #expect(Report(gateway: false, dns: false, internet: .offline).diagnosis.contains("Ağ geçidine"))
        #expect(Report(gateway: true, dns: false, internet: .offline).diagnosis.contains("DNS"))
        #expect(Report(gateway: true, dns: true, internet: .captivePortal).diagnosis.contains("Giriş"))
        #expect(Report(gateway: true, dns: true, internet: .offline).diagnosis.contains("internete"))
    }

    @Test func unknownGatewayIsSkipped() {
        let report = ConnectionHealth.Report(gateway: nil, dns: true, internet: .online)
        #expect(report.isHealthy)
        #expect(!ConnectionHealth.Report(gateway: false, dns: true, internet: .online).isHealthy)
    }
}

struct TracerouteTests {
    @Test func parsesHopsAndTimeouts() {
        let output = """
        traceroute to 1.1.1.1 (1.1.1.1), 5 hops max, 40 byte packets
         1  10.10.10.10  6.129 ms
         2  10.50.24.246  3.540 ms
         3  *
        """
        let hops = Traceroute.parse(output)
        #expect(hops == [
            Traceroute.Hop(number: 1, address: "10.10.10.10", ms: 6.129),
            Traceroute.Hop(number: 2, address: "10.50.24.246", ms: 3.540),
            Traceroute.Hop(number: 3, address: nil, ms: nil),
        ])
    }

    @Test func averagesMultipleProbes() {
        let hops = Traceroute.parse(" 1  192.168.1.1  2.0 ms  4.0 ms  6.0 ms")
        #expect(hops.first?.address == "192.168.1.1")
        #expect(hops.first?.ms == 4.0)
    }

    @Test func readsIPv6Address() {
        let hops = Traceroute.parse(" 1  fe80::1  1.5 ms")
        #expect(hops.first?.address == "fe80::1")
    }

    @Test func skipsHeaderAndEmptyOutput() {
        #expect(Traceroute.parse("").isEmpty)
        #expect(Traceroute.parse("traceroute: unknown host x").isEmpty)
    }

    @Test func rejectsOptionLikeHost() {
        #expect(Traceroute.run("-g1") == nil)
    }
}

struct ResolverInfoTests {
    private let scutil = """
    DNS configuration

    resolver #1
      search domain[0] : lan
      nameserver[0] : 192.168.2.2
      nameserver[1] : 10.10.10.10
      if_index : 11 (en0)
      flags    : Request A records

    resolver #2
      domain   : local
      options  : mdns
      timeout  : 5

    DNS configuration (for scoped queries)

    resolver #1
      nameserver[0] : 8.8.8.8
      if_index : 11 (en0)
    """

    @Test func parsesResolversUntilScopedSection() {
        let resolvers = ResolverInfo.parseResolvers(scutil)
        #expect(resolvers.count == 2)
        #expect(resolvers[0].nameservers == ["192.168.2.2", "10.10.10.10"])
        #expect(resolvers[0].searchDomains == ["lan"])
        #expect(resolvers[0].interface == "en0")
        #expect(resolvers[0].hasNameservers)
        #expect(resolvers[1].domain == "local")
        #expect(!resolvers[1].hasNameservers)
    }

    @Test func parseResolversHandlesEmptyOutput() {
        #expect(ResolverInfo.parseResolvers("").isEmpty)
    }

    @Test func hostsSkipsDefaultsCommentsAndBlankLines() {
        let hosts = """
        ##
        # Host Database
        127.0.0.1\tlocalhost
        255.255.255.255\tbroadcasthost
        ::1             localhost

        10.0.0.5  dev.local api.local  # test sunucusu
        """
        #expect(ResolverInfo.parseHosts(hosts) == [
            ResolverInfo.HostEntry(address: "10.0.0.5", names: ["dev.local", "api.local"]),
        ])
    }

    @Test func hostsKeepsExtraAliasOnLocalhost() {
        let entries = ResolverInfo.parseHosts("127.0.0.1 localhost myapp.test")
        #expect(entries.count == 1)
    }
}

struct LANDevicesTests {
    private let arp = """
    ? (10.10.10.28) at c:dc:7e:e4:a6:4c on en0 ifscope [ethernet]
    printer.lan (10.10.10.9) at a0:29:42:2a:28:30 on en0 ifscope [ethernet]
    ? (10.10.10.77) at (incomplete) on en0 ifscope [ethernet]
    ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
    ? (10.10.10.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
    """

    @Test func parsesNamesAndPadsMac() {
        let devices = LANDevices.parse(arp)
        #expect(devices.map(\.address) == ["10.10.10.9", "10.10.10.28"])
        #expect(devices[0].name == "printer.lan")
        #expect(devices[1].name == nil)
        #expect(devices[1].mac == "0C:DC:7E:E4:A6:4C")
        #expect(devices[1].interface == "en0")
    }

    @Test func skipsIncompleteMulticastAndBroadcast() {
        let devices = LANDevices.parse(arp)
        #expect(!devices.contains { $0.address == "10.10.10.77" })
        #expect(!devices.contains { $0.address == "224.0.0.251" })
        #expect(!devices.contains { $0.address == "10.10.10.255" })
    }

    @Test func sortsAddressesNumerically() {
        let output = """
        ? (10.0.0.10) at 1:2:3:4:5:6 on en0 ifscope [ethernet]
        ? (10.0.0.9) at 1:2:3:4:5:7 on en0 ifscope [ethernet]
        """
        #expect(LANDevices.parse(output).map(\.address) == ["10.0.0.9", "10.0.0.10"])
    }

    @Test func emptyOutputGivesNoDevices() {
        #expect(LANDevices.parse("").isEmpty)
    }
}

struct SignalHistoryTests {
    @Test func capsAtCapacity() {
        var history = SignalHistory()
        for _ in 0..<(SignalHistory.capacity + 3) { history = history.appending(-50) }
        #expect(history.rssi.count == SignalHistory.capacity)
    }

    @Test func countsOnlyBelowThresholdAsWeak() {
        let history = SignalHistory().appending(-69).appending(-70).appending(-71).appending(-85)
        #expect(history.weakCount == 2)
        #expect(history.minimum == -85)
    }

    @Test func graphScalesAndClamps() {
        let history = SignalHistory().appending(-90).appending(-60).appending(-30).appending(-100).appending(-10)
        #expect(history.graphValues == [0, 50, 100, 0, 100])
    }

    @Test func weakThresholdMatchesQualityLabel() {
        #expect(WifiDetails.quality(rssi: SignalHistory.weakThreshold - 1) == L("Zayıf"))
        #expect(WifiDetails.quality(rssi: SignalHistory.weakThreshold) != L("Zayıf"))
    }
}

struct SSHAuditTests {
    /// Gerçek anahtar yerine sentetik blob: tür, e ve n alanları (her biri 4 bayt uzunlukla).
    private func rsaKey(bits: Int) -> String {
        func field(_ bytes: [UInt8]) -> [UInt8] {
            let length = bytes.count
            return [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)] + bytes
        }
        let modulus: [UInt8] = [0x00, 0x80] + [UInt8](repeating: 0x11, count: bits / 8 - 1)
        let blob = field(Array("ssh-rsa".utf8)) + field([0x01, 0x00, 0x01]) + field(modulus)
        return Data(blob).base64EncodedString()
    }

    @Test func measuresRSABits() {
        #expect(SSHAudit.rsaBits(fromBase64: rsaKey(bits: 2048)) == 2048)
        #expect(SSHAudit.rsaBits(fromBase64: rsaKey(bits: 1024)) == 1024)
        #expect(SSHAudit.rsaBits(fromBase64: rsaKey(bits: 4096)) == 4096)
    }

    @Test func rejectsBrokenBlob() {
        #expect(SSHAudit.rsaBits(fromBase64: "not base64!") == nil)
        #expect(SSHAudit.rsaBits(fromBase64: Data([0, 0, 0, 200, 1]).base64EncodedString()) == nil)
    }

    @Test func flagsWeakKeysOnly() {
        let text = """
        # yorum
        ssh-rsa \(rsaKey(bits: 1024)) eski@laptop
        ssh-rsa \(rsaKey(bits: 3072)) yeni@laptop
        ssh-dss AAAAB3NzaC1kc3M= dsa@eski
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA ed@mac
        """
        let keys = SSHAudit.parseAuthorized(text)
        #expect(keys.map(\.risk) == [.weak, .ok, .weak, .ok])
        #expect(keys.map(\.line) == [2, 3, 4, 5])
        #expect(keys[0].comment == "eski@laptop")
    }

    @Test func findsKeyTypeAfterOptions() {
        let text = #"command="/bin/true",no-pty ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA deploy"#
        let keys = SSHAudit.parseAuthorized(text)
        #expect(keys.count == 1)
        #expect(keys[0].type == "ssh-ed25519")
        #expect(keys[0].comment == "deploy")
    }

    @Test func skipsUnknownTypeAndBlankLines() {
        #expect(SSHAudit.parseAuthorized("\n\nnot-a-key AAAA x\n").isEmpty)
    }

    @Test func privateKeyNamesExcludePublicHalf() {
        #expect(SSHAudit.isPrivateKeyName("id_ed25519"))
        #expect(!SSHAudit.isPrivateKeyName("id_ed25519.pub"))
        #expect(!SSHAudit.isPrivateKeyName("known_hosts"))
    }

    @Test func permissionsTooOpenWhenGroupOrOtherCanAccess() {
        #expect(!SSHAudit.PrivateKey(name: "id_a", mode: 0o600).tooOpen)
        #expect(!SSHAudit.PrivateKey(name: "id_a", mode: 0o400).tooOpen)
        #expect(SSHAudit.PrivateKey(name: "id_a", mode: 0o644).tooOpen)
        #expect(SSHAudit.PrivateKey(name: "id_a", mode: 0o660).tooOpen)
    }

    @Test func readsHomeDirectory() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-audit-\(UUID().uuidString)")
        let ssh = home.appendingPathComponent(".ssh")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try "ssh-dss AAAA x".write(to: ssh.appendingPathComponent("authorized_keys"), atomically: true, encoding: .utf8)
        try "k".write(to: ssh.appendingPathComponent("id_rsa"), atomically: true, encoding: .utf8)
        try "p".write(to: ssh.appendingPathComponent("id_rsa.pub"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ssh.appendingPathComponent("id_rsa").path)

        let result = SSHAudit.read(home: home)
        #expect(result.authorized.count == 1)
        #expect(result.privateKeys.map(\.name) == ["id_rsa"])
        #expect(result.privateKeys.first?.tooOpen == true)
    }

    @Test func missingSSHDirectoryGivesEmptyResult() {
        let result = SSHAudit.read(home: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        #expect(result.authorized.isEmpty && result.privateKeys.isEmpty)
    }
}

struct CertificateExpiryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func classifiesByBoundary() {
        #expect(CertificateExpiry.status(notAfter: now.addingTimeInterval(-1), now: now) == .expired)
        #expect(CertificateExpiry.status(notAfter: now, now: now) == .expired)
        #expect(CertificateExpiry.status(notAfter: now.addingTimeInterval(86_400 * 30), now: now) == .expiringSoon)
        #expect(CertificateExpiry.status(notAfter: now.addingTimeInterval(86_400 * 30 + 1), now: now) == .valid)
    }

    @Test func attentionDropsValidAndSortsOldestFirst() {
        let items = [
            CertificateExpiry.Item(name: "soon", notAfter: now.addingTimeInterval(86_400 * 5), isCA: false),
            CertificateExpiry.Item(name: "fine", notAfter: now.addingTimeInterval(86_400 * 400), isCA: false),
            CertificateExpiry.Item(name: "old", notAfter: now.addingTimeInterval(-86_400 * 90), isCA: false),
        ]
        #expect(CertificateExpiry.attention(items, now: now).map(\.name) == ["old", "soon"])
    }

    @Test func daysLeftIsNegativeInThePast() {
        #expect(CertificateExpiry.daysLeft(now.addingTimeInterval(86_400 * 3 + 100), now: now) == 3)
        #expect(CertificateExpiry.daysLeft(now.addingTimeInterval(-86_400 * 2 - 100), now: now) == -3)
    }
}

struct BluetoothBatteryTests {
    private let json = """
    {"SPBluetoothDataType":[{"device_connected":[
      {"Logi K650":{"device_batteryLevelMain":"%100","device_minorType":"Keyboard"}},
      {"MX Anywhere 3S":{"device_minorType":"Mouse"}},
      {"AirPods":{"device_batteryLevelLeft":"85%","device_batteryLevelRight":"%80","device_batteryLevelCase":"%40","device_minorType":"Headphones"}}
    ],"device_not_connected":[{"Old":{"device_batteryLevelMain":"%10"}}]}]}
    """

    @Test func parsesBothPercentFormats() {
        #expect(BluetoothBattery.percent("%100") == 100)
        #expect(BluetoothBattery.percent("85%") == 85)
        #expect(BluetoothBattery.percent("abc") == nil)
        #expect(BluetoothBattery.percent("%250") == nil)
    }

    @Test func listsConnectedDevicesOnly() {
        let devices = BluetoothBattery.parse(Data(json.utf8))
        #expect(devices.map(\.name) == ["AirPods", "Logi K650", "MX Anywhere 3S"])
    }

    @Test func readsAllBatteryLevels() {
        let devices = BluetoothBattery.parse(Data(json.utf8))
        let airpods = devices.first { $0.name == "AirPods" }
        #expect(airpods?.levels == [
            BluetoothBattery.Level(label: "Sol", percent: 85),
            BluetoothBattery.Level(label: "Sağ", percent: 80),
            BluetoothBattery.Level(label: "Kılıf", percent: 40),
        ])
        #expect(airpods?.kind == "Headphones")
    }

    @Test func deviceWithoutBatteryHasNoLevels() {
        let devices = BluetoothBattery.parse(Data(json.utf8))
        #expect(devices.first { $0.name == "MX Anywhere 3S" }?.levels.isEmpty == true)
    }

    @Test func invalidJSONGivesNoDevices() {
        #expect(BluetoothBattery.parse(Data("{".utf8)).isEmpty)
        #expect(BluetoothBattery.parse(Data("{}".utf8)).isEmpty)
    }
}

struct CommandRunnerTests {
    @Test func returnsNilForMissingExecutable() {
        #expect(CommandRunner.run("/nonexistent/tool", []) == nil)
    }

    @Test func capturesOutputWithoutShell() {
        #expect(CommandRunner.run("/bin/echo", ["a b", "$HOME"])?.trimmingCharacters(in: .whitespacesAndNewlines) == "a b $HOME")
    }

    @Test func stopsSlowCommandAtTimeout() {
        let start = Date()
        _ = CommandRunner.run("/bin/sleep", ["5"], timeout: 0.5)
        #expect(Date().timeIntervalSince(start) < 3)
    }
}

struct LossAlertTests {
    @Test func firesOnceAfterSustainedLoss() {
        var alert = LossAlert()
        let r1 = alert.evaluate(lossPercent: 100)
        #expect(!r1)
        let r2 = alert.evaluate(lossPercent: 100)
        #expect(!r2)
        let r3 = alert.evaluate(lossPercent: 100)
        #expect(r3)
        let r4 = alert.evaluate(lossPercent: 100)
        #expect(!r4)
    }

    @Test func singleBadSampleDoesNotFire() {
        var alert = LossAlert()
        let r5 = alert.evaluate(lossPercent: 0)
        #expect(!r5)
        let r6 = alert.evaluate(lossPercent: 100)
        #expect(!r6)
        let r7 = alert.evaluate(lossPercent: 0)
        #expect(!r7)
    }

    @Test func rearmsAfterRecovery() {
        var alert = LossAlert()
        for _ in 0..<3 { _ = alert.evaluate(lossPercent: 100) }
        let r8 = alert.evaluate(lossPercent: 0)
        #expect(!r8)
        let r9 = alert.evaluate(lossPercent: 100)
        #expect(!r9)
        let r10 = alert.evaluate(lossPercent: 100)
        #expect(!r10)
        let r11 = alert.evaluate(lossPercent: 100)
        #expect(r11)
    }

    @Test func thresholdIsInclusive() {
        var alert = LossAlert()
        for _ in 0..<2 { _ = alert.evaluate(lossPercent: LossAlert.threshold) }
        let r12 = alert.evaluate(lossPercent: LossAlert.threshold)
        #expect(r12)
    }

    @Test func historyHoldsOneHour() {
        #expect(LatencyHistory.capacity * 10 == 3600)
    }
}

struct DigAnswerTests {
    @Test func acceptsAddressLines() {
        #expect(ConnectionHealth.digAnswered("17.253.144.10\n"))
        #expect(ConnectionHealth.digAnswered("2620:149:af0::10\n"))
    }

    @Test func rejectsTimeoutAndEmptyOutput() {
        #expect(!ConnectionHealth.digAnswered(";; communications error to 10.0.0.1#53: timed out\n;; no servers could be reached\n"))
        #expect(!ConnectionHealth.digAnswered(""))
        #expect(!ConnectionHealth.digAnswered("\n  \n"))
    }
}

struct CertificateAuthorityFilterTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func attentionSkipsCAByDefaultAndCountsThem() {
        let items = [
            CertificateExpiry.Item(name: "wwdr", notAfter: now.addingTimeInterval(-86_400), isCA: true),
            CertificateExpiry.Item(name: "kişisel", notAfter: now.addingTimeInterval(-86_400), isCA: false),
        ]
        #expect(CertificateExpiry.attention(items, now: now).map(\.name) == ["kişisel"])
        #expect(CertificateExpiry.skippedCA(items, now: now) == 1)
    }

    @Test func validCAIsNotCountedAsSkipped() {
        let items = [CertificateExpiry.Item(name: "root", notAfter: now.addingTimeInterval(86_400 * 900), isCA: true)]
        #expect(CertificateExpiry.skippedCA(items, now: now) == 0)
    }
}

struct LANDeviceNamesTests {
    private func device(_ address: String, name: String? = nil) -> LANDevices.Device {
        LANDevices.Device(address: address, mac: "AA:BB:CC:DD:EE:FF", name: name, interface: "en0")
    }

    @Test func fillsMissingNamesOnly() {
        let devices = [device("10.0.0.2"), device("10.0.0.3", name: "printer.lan")]
        let named = LANDevices.applying(names: ["10.0.0.2": "mac.local", "10.0.0.3": "baska.local"], to: devices)
        #expect(named.map(\.name) == ["mac.local", "printer.lan"])
    }

    @Test func leavesUnresolvedDevicesNameless() {
        let named = LANDevices.applying(names: [:], to: [device("10.0.0.9")])
        #expect(named[0].name == nil)
    }

    @Test func applyingDoesNotMutateInput() {
        let devices = [device("10.0.0.2")]
        _ = LANDevices.applying(names: ["10.0.0.2": "x.local"], to: devices)
        #expect(devices[0].name == nil)
    }

    @Test func cleansHostnames() {
        #expect(LANDevices.cleanHostname("mac.local.", address: "10.0.0.2") == "mac.local")
        #expect(LANDevices.cleanHostname("  ", address: "10.0.0.2") == nil)
        #expect(LANDevices.cleanHostname("10.0.0.2", address: "10.0.0.2") == nil)
        #expect(LANDevices.cleanHostname("", address: "10.0.0.2") == nil)
    }

    @Test func reverseLookupRejectsNonAddress() {
        #expect(LANDevices.reverseName(for: "not-an-ip") == nil)
        #expect(LANDevices.reverseName(for: "-1") == nil)
    }

    @Test func resolveReturnsWithinTimeoutForUnroutableAddresses() {
        let start = Date()
        _ = LANDevices.resolveNames(for: ["192.0.2.1"], timeout: 1)
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
