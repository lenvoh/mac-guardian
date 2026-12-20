import Foundation

/// Side-effect boundary of the recovery engine. Tests inject a fake.
protocol SoundBridgeEnvironment: AnyObject {
    func probe() throws -> AudioSnapshot
    func pids(of name: String) -> [Int]
    func setDefaultOutput(_ id: UInt32) -> Bool
    func isAlive(_ pid: Int) -> Bool
    @discardableResult func sendSignal(_ pid: Int, _ signal: Int32) -> Bool
    func openApp(at path: String) -> (success: Bool, error: String?)
    func readDeviceState() -> DeviceStatePayload?
    func legacyNativeTarget() -> (uid: String, armed: Bool)?
}

final class RealSoundBridgeEnvironment: SoundBridgeEnvironment {
    private let probeClient = CoreAudioProbe()
    private let deviceStateURL: URL
    private let legacyStateURL: URL
    private let logger: FileLogger

    init(logger: FileLogger,
         deviceStateURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SoundBridge/device-state.json"),
         legacyStateURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SoundBridgeWatchdog/state.json")) {
        self.logger = logger
        self.deviceStateURL = deviceStateURL
        self.legacyStateURL = legacyStateURL
    }

    func probe() throws -> AudioSnapshot {
        try probeClient.snapshot()
    }

    func pids(of name: String) -> [Int] {
        ProcessList.pids(of: name)
    }

    func setDefaultOutput(_ id: UInt32) -> Bool {
        probeClient.setDefaultOutput(id)
    }

    func isAlive(_ pid: Int) -> Bool {
        ProcessList.isAlive(pid)
    }

    @discardableResult
    func sendSignal(_ pid: Int, _ signal: Int32) -> Bool {
        ProcessList.sendSignal(pid, signal)
    }

    func openApp(at path: String) -> (success: Bool, error: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-a", path]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        do {
            try process.run()
        } catch {
            return (false, error.localizedDescription)
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let err = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0 { return (true, nil) }
        return (false, err?.isEmpty == false ? err : "退出码 \(process.terminationStatus)")
    }

    func readDeviceState() -> DeviceStatePayload? {
        loadDeviceState(at: deviceStateURL)
    }

    /// Reads the legacy watchdog state only to migrate `targetPhysicalUID`.
    func legacyNativeTarget() -> (uid: String, armed: Bool)? {
        guard let data = try? Data(contentsOf: legacyStateURL),
              let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any],
              let uid = payload["targetPhysicalUID"] as? String, !uid.isEmpty else { return nil }
        let armed = (payload["armed"] as? Bool) ?? true
        return (uid, armed)
    }
}
