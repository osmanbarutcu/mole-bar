import Foundation

/// Sabit yoldaki bir komutu kabuksuz çalıştırır. Argümanlar tek tek verilir, kullanıcı girdisi kabuğa girmez.
enum CommandRunner {
    /// Komut yoksa veya başlamazsa nil döner. Süre dolarsa süreç durdurulur ve o ana kadarki çıktı döner.
    /// Çıkış kodu denetlenmez: `ping` kayıpta 2 döner ama çıktısı yine ayrıştırılır.
    nonisolated static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 10) -> String? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}
