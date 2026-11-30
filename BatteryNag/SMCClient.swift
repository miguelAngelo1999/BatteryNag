//
//  SMCClient.swift
//  BatteryNag
//
//  Communicates with the privileged SMC helper daemon (/tmp/batterynag-helper.sock)
//  and reads non-privileged IOKit power/clamshell state.
//

import Foundation
import IOKit

enum ChargeBackend: String {
    case chte = "chte"
    case ch0b = "ch0b"
    case bclm = "bclm"
    case chie = "chie"
    case ch0i = "ch0i"
    case none = "none"

    var isPassiveInhibit: Bool {
        switch self {
        case .chte, .ch0b, .bclm: return true
        case .chie, .ch0i, .none: return false
        }
    }

    var isAdapterCutoff: Bool {
        switch self {
        case .chie, .ch0i: return true
        case .chte, .ch0b, .bclm, .none: return false
        }
    }

    var displayName: String {
        switch self {
        case .chte: return "SMC Charge Inhibit (CHTE)"
        case .ch0b: return "SMC Charge Inhibit (CH0B/CH0C)"
        case .bclm: return "SMC Charge Limit (BCLM)"
        case .chie: return "SMC Adapter Mode (CHIE)"
        case .ch0i: return "SMC Adapter Mode (CH0I)"
        case .none: return "Unavailable"
        }
    }
}

struct HelperStatus: Equatable {
    var connected: Bool = false
    var version: Int = 0
    var backend: ChargeBackend = .none
    var supportsPassiveInhibit: Bool = false
    var dischargeKey: String = "none"
    var inhibited: Bool = false
    var discharging: Bool = false
    var chieRaw: UInt8 = 0
    var clamshellClosed: Bool = false
    var legacyHelperDetected: Bool = false
    var errorMessage: String? = nil

    static let expectedVersion = 2

    var isUpToDate: Bool {
        connected && version >= HelperStatus.expectedVersion && backend != .none
    }

    var supportsActiveDischarge: Bool {
        dischargeKey == "chie" || dischargeKey == "ch0i"
    }
}

final class HelperClient {
    static let socketPath = "/tmp/batterynag-helper.sock"
    static let legacyPipePath = "/tmp/batterynag.pipe"

    private let queue = DispatchQueue(label: "com.virgoh.BatteryNag.helperIPC", qos: .userInitiated)

    // MARK: - Asynchronous commands (never block main thread)

    func queryStatus(completion: @escaping (HelperStatus) -> Void) {
        sendAsync("status", completion: completion)
    }

    func setInhibit(completion: @escaping (HelperStatus) -> Void) {
        sendAsync("inhibit", completion: completion)
    }

    func setDischarge(completion: @escaping (HelperStatus) -> Void) {
        sendAsync("discharge", completion: completion)
    }

    func setAllow(completion: @escaping (HelperStatus) -> Void) {
        sendAsync("allow", completion: completion)
    }

    func setLimit(_ percent: Int, completion: @escaping (HelperStatus) -> Void) {
        let clamped = min(100, max(20, percent))
        sendAsync("limit \(clamped)", completion: completion)
    }

    func sendHeartbeat(completion: @escaping (HelperStatus) -> Void) {
        sendAsync("heartbeat", completion: completion)
    }

    // Send magsafe_led command (best-effort — no-ops if hardware unsupported)
    func sendMagSafeLED(_ value: Int) {
        sendAsync("magsafe_led \(value)") { _ in }  // fire-and-forget
    }

    func sendMagSafeAuto() {
        sendAsync("magsafe_auto") { _ in }  // fire-and-forget
    }

    // Synchronous allow used strictly during app termination so hardware is restored before exit.
    @discardableResult
    func allowSync() -> HelperStatus {
        return sendSync("allow")
    }

    // MARK: - Non-privileged IOKit helpers

    static func readClamshellClosed() -> Bool {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard svc != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(svc) }
        guard let cfProp = IORegistryEntryCreateCFProperty(svc, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) else {
            return false
        }
        return (cfProp.takeRetainedValue() as? Bool) ?? false
    }

    // MARK: - Privileged helper installer (standard macOS admin prompt)

    func findInstallScriptPath() -> String? {
        if let resPath = Bundle.main.resourcePath {
            let bundled = (resPath as NSString).appendingPathComponent("helper/install-helper.sh")
            if FileManager.default.isExecutableFile(atPath: bundled) {
                return bundled
            }
        }
        let cwd = FileManager.default.currentDirectoryPath
        let local = (cwd as NSString).appendingPathComponent("helper/install-helper.sh")
        if FileManager.default.isExecutableFile(atPath: local) {
            return local
        }
        return nil
    }

    func installOrUpdateHelper(completion: @escaping (Bool, String, Bool) -> Void) {
        guard let scriptPath = findInstallScriptPath() else {
            DispatchQueue.main.async {
                completion(false, "Could not locate helper/install-helper.sh inside the app bundle.", false)
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            // Escape single quotes for shell, then double quotes/backslashes for AppleScript
            let shellCmd = "'\(scriptPath.replacingOccurrences(of: "'", with: "'\\''"))'"
            let escapedForAS = shellCmd
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let prompt = "BatteryNag needs administrator permission to install its SMC helper daemon to enforce your charge limit and Sailing Mode."
            let appleScript = "do shell script \"\(escapedForAS)\" with prompt \"\(prompt)\" with administrator privileges"

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
                let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ok = (proc.terminationStatus == 0)
                let cancelled = !ok && (errStr.contains("-128") || errStr.localizedCaseInsensitiveContains("User canceled"))
                let msg: String
                if ok {
                    msg = outStr.isEmpty ? "SMC helper installed and running." : outStr
                } else if cancelled {
                    msg = "Installation cancelled."
                } else {
                    msg = errStr.isEmpty ? "Installation failed (exit \(proc.terminationStatus))." : errStr
                }
                DispatchQueue.main.async { completion(ok, msg, cancelled) }
            } catch {
                DispatchQueue.main.async { completion(false, error.localizedDescription, false) }
            }
        }
    }

    // MARK: - Low-level Unix domain socket transport

    private func sendAsync(_ command: String, completion: @escaping (HelperStatus) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let result = self.sendSync(command)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func sendSync(_ command: String) -> HelperStatus {
        var status = HelperStatus()
        status.clamshellClosed = HelperClient.readClamshellClosed()
        status.legacyHelperDetected = FileManager.default.fileExists(atPath: HelperClient.legacyPipePath)
            && !FileManager.default.fileExists(atPath: HelperClient.socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            status.errorMessage = "socket() failed"
            return status
        }
        defer { close(fd) }

        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 500_000) // 500ms timeout
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(HelperClient.socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            status.errorMessage = "socket path too long"
            return status
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = UInt8(bitPattern: b)
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            status.errorMessage = status.legacyHelperDetected
                ? "Legacy helper detected — update required"
                : "Helper daemon not running"
            return status
        }

        let payload = Array((command + "\n").utf8)
        let sent = payload.withUnsafeBytes { ptr in
            Darwin.write(fd, ptr.baseAddress, ptr.count)
        }
        guard sent == payload.count else {
            status.errorMessage = "write to helper failed"
            return status
        }

        var buf = [UInt8](repeating: 0, count: 512)
        let n = Darwin.read(fd, &buf, buf.count - 1)
        guard n > 0 else {
            status.errorMessage = "no response from helper"
            return status
        }

        let line = String(bytes: buf[0..<n], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Self.parseResponse(line, clamshellClosed: status.clamshellClosed)
    }

    static func parseResponse(_ line: String, clamshellClosed: Bool) -> HelperStatus {
        var status = HelperStatus()
        status.clamshellClosed = clamshellClosed
        let tokens = line.split(separator: " ").map(String.init)
        guard let first = tokens.first else {
            status.errorMessage = "empty helper response"
            return status
        }

        var kv: [String: String] = [:]
        for token in tokens.dropFirst() {
            let parts = token.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                kv[parts[0]] = parts[1]
            }
        }

        status.connected = true
        if let b = kv["backend"], let parsed = ChargeBackend(rawValue: b) {
            status.backend = parsed
        }

        if first == "err" {
            status.errorMessage = kv["msg"] ?? "helper_error"
            return status
        }

        guard first == "ok" else {
            status.connected = false
            status.errorMessage = "unexpected response: \(line)"
            return status
        }

        status.version = Int(kv["version"] ?? "0") ?? 0
        status.supportsPassiveInhibit = (kv["passive"] == "1")
        status.dischargeKey = kv["discharge_key"] ?? "none"
        status.inhibited = (kv["inhibited"] == "1")
        status.discharging = (kv["discharging"] == "1")
        if let chieStr = kv["chie"] {
            let clean = chieStr.hasPrefix("0x") ? String(chieStr.dropFirst(2)) : chieStr
            status.chieRaw = UInt8(clean, radix: 16) ?? 0
        }
        if let clam = kv["clamshell"] {
            status.clamshellClosed = (clam == "1")
        }
        return status
    }
}
