//
//  BatteryMonitor.swift
//  BatteryNag
//
//  Monitors battery telemetry and enforces charge limits, sailing mode,
//  heat protection, sleep behavior, and low-battery warnings via the
//  privileged SMC helper daemon.
//

import Foundation
import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Combine
import UserNotifications
import ServiceManagement

// MARK: - Power telemetry snapshot
struct PowerSnapshot {
    let adapterWatts: Double
    let adapterVolts: Double
    let adapterAmps: Double
    let systemLoadWatts: Double
    let batteryVolts: Double
    let batteryAmps: Double
    let batteryFlowWatts: Double
    let timestamp: Date
}

// MARK: - Schedule task
struct ScheduleTask: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var weekday: Int       // 1=Sun … 7=Sat, 0=daily
    var hour: Int
    var action: TaskAction
    var lastRun: Date?

    enum TaskAction: String, Codable, CaseIterable {
        case topUp        = "Top Up to 100%"
        case resetLimit   = "Reset Charge Limit"
        case lowPowerOn   = "Enable Low Power Mode"
        case lowPowerOff  = "Disable Low Power Mode"
    }
}

// MARK: - Energy-using app
struct EnergyApp: Identifiable {
    let id = UUID()
    let name: String
    let energyImpact: Double
    let pid: Int
}

class BatteryMonitor: ObservableObject {
    static weak var shared: BatteryMonitor?

    // MARK: - Settings
    @Published var warnThreshold: Int {
        didSet { UserDefaults.standard.set(warnThreshold, forKey: "warnThreshold") }
    }
    @Published var criticalThreshold: Int {
        didSet { UserDefaults.standard.set(criticalThreshold, forKey: "criticalThreshold") }
    }
    @Published var checkInterval: Int {
        didSet { UserDefaults.standard.set(checkInterval, forKey: "checkInterval"); restartTimer() }
    }
    @Published var speakWarnings: Bool {
        didSet { UserDefaults.standard.set(speakWarnings, forKey: "speakWarnings") }
    }
    @Published var forceSleepEnabled: Bool {
        didSet { UserDefaults.standard.set(forceSleepEnabled, forKey: "forceSleepEnabled") }
    }
    @Published var chargeLimitEnabled: Bool {
        didSet {
            UserDefaults.standard.set(chargeLimitEnabled, forKey: "chargeLimitEnabled")
            if !chargeLimitEnabled {
                policyState.sailingPaused = false
                policyState.limitHoldActive = false
                persistPolicyState()
            } else if !oldValue && !helperStatus.isUpToDate {
                promptToInstallHelper()
            }
            evaluateCharging(forceApply: true)
        }
    }
    @Published var chargeLimit: Int {
        didSet {
            UserDefaults.standard.set(chargeLimit, forKey: "chargeLimit")
            if helperStatus.backend == .bclm && chargeLimitEnabled {
                helper.setLimit(chargeLimit) { [weak self] st in self?.handleHelperStatus(st) }
            }
            evaluateCharging(forceApply: true)
        }
    }
    @Published var sailingModeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(sailingModeEnabled, forKey: "sailingModeEnabled")
            if !sailingModeEnabled {
                policyState.sailingPaused = false
                persistPolicyState()
            }
            evaluateCharging(forceApply: true)
        }
    }
    @Published var sailingLevel: Int {
        didSet {
            UserDefaults.standard.set(sailingLevel, forKey: "sailingLevel")
            evaluateCharging(forceApply: true)
        }
    }
    @Published var autoDischargeAboveLimit: Bool {
        didSet {
            UserDefaults.standard.set(autoDischargeAboveLimit, forKey: "autoDischargeAboveLimit")
            evaluateCharging(forceApply: true)
        }
    }
    @Published var heatProtectionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(heatProtectionEnabled, forKey: "heatProtectionEnabled")
            evaluateHeat()
            evaluateCharging(forceApply: true)
        }
    }
    @Published var maxTemperature: Double {
        didSet {
            UserDefaults.standard.set(maxTemperature, forKey: "maxTemperature")
            evaluateHeat()
            evaluateCharging(forceApply: true)
        }
    }
    @Published var topUpActive: Bool = false {
        didSet {
            guard topUpActive != oldValue else { return }
            if topUpActive {
                log("Top Up active — charging to 100% until unplugged")
                sendNotification(title: "Top Up Active", body: "Charging to 100% until unplugged.")
            } else {
                log("Top Up ended")
            }
            evaluateCharging(forceApply: true)
        }
    }
    @Published var lowPowerModeEnabled: Bool = false {
        didSet {
            guard lowPowerModeEnabled != oldValue, !syncingLowPowerMode else { return }
            applyLowPowerMode(lowPowerModeEnabled)
        }
    }
    @Published var lastCalibrationDate: Date? {
        didSet { UserDefaults.standard.set(lastCalibrationDate, forKey: "lastCalibrationDate") }
    }
    @Published var calibrationReminderDays: Int {
        didSet { UserDefaults.standard.set(calibrationReminderDays, forKey: "calibrationReminderDays") }
    }
    @Published var launchAtLogin: Bool = false
    @Published var showPercentageInMenuBar: Bool {
        didSet { UserDefaults.standard.set(showPercentageInMenuBar, forKey: "showPercentageInMenuBar") }
    }
    // Sleep behavior
    @Published var preventSleepUntilLimit: Bool {
        didSet {
            UserDefaults.standard.set(preventSleepUntilLimit, forKey: "preventSleepUntilLimit")
            evaluateSleepBehavior()
        }
    }
    @Published var reenableSleepOnUnplug: Bool {
        didSet {
            UserDefaults.standard.set(reenableSleepOnUnplug, forKey: "reenableSleepOnUnplug")
            evaluateSleepBehavior()
        }
    }
    // Schedule tasks
    @Published var scheduleTasks: [ScheduleTask] = [] {
        didSet { saveTasks() }
    }
    @Published var taskHistory: [String] = []

    // MARK: - Live state
    @Published var batteryLevel: Int = 100
    @Published var batteryTemperature: Double = 0.0
    @Published var batteryHealth: Int = 100
    @Published var cycleCount: Int = 0
    @Published var designCapacity: Int = 0
    @Published var maxCapacity: Int = 0
    @Published var nominalCapacity: Int = 0
    @Published var adapterName: String = ""
    @Published var adapterWatts: Int = 0
    @Published var adapterVolts: Double = 0
    @Published var adapterAmps: Double = 0
    @Published var adapterSerial: String = ""
    @Published var isOnBattery: Bool = false
    @Published var isPhysicallyPluggedIn: Bool = false
    @Published var isCharging: Bool = false
    @Published var heatProtectionActive: Bool = false
    @Published var lastWarningTime: Date? = nil
    @Published var logEntries: [String] = []
    @Published var powerSnapshot: PowerSnapshot? = nil
    @Published var powerHistory: [Double] = []
    @Published var tempHistory: [Double] = []
    @Published var levelHistory: [Double] = []
    @Published var energyApps: [EnergyApp] = []

    // MARK: - Charge control & helper state
    @Published var helperStatus: HelperStatus = HelperStatus()
    @Published var chargeControlStatus: String = "Checking..."
    @Published var sailingPaused: Bool = false
    @Published var chargeInhibited: Bool = false
    @Published var isAdapterCutByUs: Bool = false
    @Published var clamshellGuarded: Bool = false
    @Published var isInstallingHelper: Bool = false
    @Published var helperInstallMessage: String? = nil
    @Published var sleepPreventActive: Bool = false

    private let helper = HelperClient()
    private var policyState = ChargePolicyState()
    private var lastDesiredCommand: ChargeCommand? = nil
    private var pendingAdapterCut = false
    private var lastCommandSentAt: Date = .distantPast
    private var loggedHelperDisconnected = false
    private var loggedClamshellGuard = false
    private var hasPromptedForHelper = false
    private var sleepPreventAssertionID: IOPMAssertionID = 0
    private var powerSourceRunLoopSource: CFRunLoopSource? = nil
    private var isShowingAlert = false
    private var syncingLowPowerMode = false

    private let maxHistory = 60
    private var timer: Timer?
    private var scheduleTimer: Timer?
    private var energyTimer: Timer?
    private var powerTimer: Timer?     // fast 2s refresh for power flow UI
    private var heartbeatTimer: Timer? // 20s watchdog heartbeat & drift check
    private var pulseTimer: Timer?     // 1s LED-blink pulse when discharging
    private var hasNaggedThisCycle = false
    private let synthesizer = NSSpeechSynthesizer()

    // MARK: - Computed
    // Toggles every ~1s when discharging — visual equivalent of MagSafe LED blink
    @Published var dischargePulse: Bool = false

    var menuBarIcon: String {
        if topUpActive || isCharging { return "battery.100.bolt" }
        if batteryLevel <= criticalThreshold { return "battery.0" }
        if batteryLevel <= warnThreshold     { return "battery.25" }
        if batteryLevel <= 60                { return "battery.50" }
        if batteryLevel <= 80                { return "battery.75" }
        return "battery.100"
    }
    var rechargeThreshold: Int {
        ChargePolicyEngine.rechargeThreshold(chargeLimit: chargeLimit, sailingLevel: sailingLevel)
    }
    var batteryHealthPercent: Double {
        guard designCapacity > 0 else { return 100 }
        return Double(maxCapacity) / Double(designCapacity) * 100
    }
    var timeToEmpty: Int {
        guard isOnBattery, !isCharging else { return 65535 }
        return 65535
    }

    // MARK: - Init / Deinit
    init() {
        let d = UserDefaults.standard
        self.warnThreshold           = d.object(forKey: "warnThreshold")           as? Int    ?? 40
        self.criticalThreshold       = d.object(forKey: "criticalThreshold")       as? Int    ?? 20
        self.checkInterval           = d.object(forKey: "checkInterval")           as? Int    ?? 30
        self.speakWarnings           = d.object(forKey: "speakWarnings")           as? Bool   ?? true
        self.forceSleepEnabled       = d.object(forKey: "forceSleepEnabled")       as? Bool   ?? true
        self.chargeLimitEnabled      = d.object(forKey: "chargeLimitEnabled")      as? Bool   ?? false
        self.chargeLimit             = d.object(forKey: "chargeLimit")             as? Int    ?? 80
        self.sailingModeEnabled      = d.object(forKey: "sailingModeEnabled")      as? Bool   ?? false
        self.sailingLevel            = d.object(forKey: "sailingLevel")            as? Int    ?? 5
        self.autoDischargeAboveLimit = d.object(forKey: "autoDischargeAboveLimit") as? Bool   ?? true
        self.heatProtectionEnabled   = d.object(forKey: "heatProtectionEnabled")   as? Bool   ?? true
        self.maxTemperature          = d.object(forKey: "maxTemperature")          as? Double ?? 35.0
        self.lastCalibrationDate     = d.object(forKey: "lastCalibrationDate")     as? Date
        self.calibrationReminderDays = d.object(forKey: "calibrationReminderDays") as? Int    ?? 30
        self.showPercentageInMenuBar = d.object(forKey: "showPercentageInMenuBar") as? Bool   ?? true
        self.preventSleepUntilLimit  = d.object(forKey: "preventSleepUntilLimit")  as? Bool   ?? false
        self.reenableSleepOnUnplug   = d.object(forKey: "reenableSleepOnUnplug")   as? Bool   ?? true
        self.lowPowerModeEnabled     = BatteryMonitor.readLowPowerMode()
        self.launchAtLogin           = d.object(forKey: "launchAtLogin")           as? Bool   ?? false
        self.scheduleTasks           = loadTasks()

        let persistedSailingPaused   = d.object(forKey: "sailingPaused")           as? Bool   ?? false
        self.policyState             = ChargePolicyState(sailingPaused: persistedSailingPaused, limitHoldActive: false)
        self.sailingPaused           = persistedSailingPaused

        BatteryMonitor.shared = self

        // Auto-enable launch at login on first run if not previously set
        if d.object(forKey: "launchAtLogin") == nil {
            DispatchQueue.main.async { self.setLaunchAtLogin(true) }
        }

        requestNotificationPermission()
        registerPowerAndLifecycleObservers()
        refreshHelperStatus { [weak self] in
            guard let self = self else { return }
            self.checkBattery()
            if self.chargeLimitEnabled && !self.helperStatus.isUpToDate && !self.hasPromptedForHelper {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                    guard let self = self, self.chargeLimitEnabled, !self.helperStatus.isUpToDate else { return }
                    self.promptToInstallHelper()
                }
            }
        }
        startTimer()
        startScheduleTimer()
        startEnergyTimer()
        startPowerTimer()
        startHeartbeatTimer()
        startPulseTimer()
        refreshPowerTelemetry()
        checkCalibrationReminder()
    }

    deinit {
        pulseTimer?.invalidate()
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        releaseSleepAssertion()
    }

    // MARK: - Power & system lifecycle observers
    private func registerPowerAndLifecycleObservers() {
        // Immediate callback whenever battery level or power source changes
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ rawCtx in
            guard let rawCtx = rawCtx else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(rawCtx).takeUnretainedValue()
            DispatchQueue.main.async {
                monitor.checkBattery()
            }
        }, ctx)?.takeRetainedValue() {
            powerSourceRunLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }

        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(handleWillSleep),
                         name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleDidWake),
                         name: NSWorkspace.didWakeNotification, object: nil)

        NotificationCenter.default.addObserver(self, selector: #selector(handleWillTerminate),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func handleWillSleep() {
        // If adapter cutoff (CHIE) is active and battery is near/below recharge floor,
        // restore adapter power before sleep so the Mac doesn't drain while sleeping.
        if isAdapterCutByUs && batteryLevel <= max(25, rechargeThreshold) {
            log("System sleeping near threshold (\(batteryLevel)%) — restoring adapter inflow")
            helper.setAllow { [weak self] st in self?.handleHelperStatus(st) }
        }
        releaseSleepAssertion()
    }

    @objc private func handleDidWake() {
        log("System woke from sleep — verifying charge limit state")
        refreshHelperStatus { [weak self] in
            self?.checkBattery()
        }
    }

    @objc private func handleWillTerminate() {
        cleanupBeforeExit()
    }

    func cleanupBeforeExit() {
        releaseSleepAssertion()
        if chargeInhibited || isAdapterCutByUs || helperStatus.inhibited || helperStatus.discharging {
            _ = helper.allowSync()
        }
    }

    // MARK: - Timers
    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(checkInterval), repeats: true) { [weak self] _ in
            self?.checkBattery()
        }
    }
    private func restartTimer() { timer?.invalidate(); startTimer() }

    private func startScheduleTimer() {
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.runScheduledTasks()
        }
    }

    private func startEnergyTimer() {
        refreshEnergyApps()
        energyTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshEnergyApps()
        }
    }

    private func startPowerTimer() {
        powerTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPowerTelemetry()
        }
    }

    private func startHeartbeatTimer() {
        // 60s interval — well within the 300s helper watchdog window
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.heartbeatAndVerifyHardware()
        }
    }

    private func startPulseTimer() {
        // 1s pulse to blink menu bar icon (and attempt MagSafe LED) during discharge
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let discharging = self.isAdapterCutByUs
            DispatchQueue.main.async {
                if discharging {
                    self.dischargePulse.toggle()
                } else if self.dischargePulse {
                    self.dischargePulse = false
                }
            }
        }
    }

    // Feeds the helper's safety watchdog and detects any SMC firmware drift
    private func heartbeatAndVerifyHardware() {
        helper.sendHeartbeat { [weak self] st in
            guard let self = self else { return }
            let wasConnected = self.helperStatus.isUpToDate
            self.handleHelperStatus(st)
            if !wasConnected && st.isUpToDate {
                self.log("SMC helper connected: \(st.backend.displayName)")
                self.evaluateCharging(forceApply: true)
                return
            }
            // Re-evaluate to correct any hardware drift (e.g. macOS reset SMC key)
            self.evaluateCharging(forceApply: false)
        }
    }

    // MARK: - Helper management
    func refreshHelperStatus(completion: (() -> Void)? = nil) {
        helper.queryStatus { [weak self] st in
            guard let self = self else { return }
            self.handleHelperStatus(st)
            completion?()
        }
    }

    func promptToInstallHelper() {
        guard !isInstallingHelper, !helperStatus.isUpToDate else { return }
        hasPromptedForHelper = true
        let isUpdate = helperStatus.legacyHelperDetected

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = isUpdate ? "Update BatteryNag SMC Helper?" : "Install BatteryNag SMC Helper?"
        alert.informativeText = isUpdate
            ? "Your installed BatteryNag helper is outdated and cannot stop charging on this version of macOS.\n\nClick Update Now to install the new SMC helper (you will be prompted for Touch ID or your administrator password)."
            : "BatteryNag needs its privileged SMC helper to enforce your \(chargeLimit)% charge limit and Sailing Mode.\n\nClick Install Now to authorize with Touch ID or your administrator password."
        alert.alertStyle = .informational
        alert.addButton(withTitle: isUpdate ? "Update Now" : "Install Now")
        alert.addButton(withTitle: "Not Now")
        alert.window.level = .floating

        if alert.runModal() == .alertFirstButtonReturn {
            installOrUpdateHelper()
        }
    }

    func installOrUpdateHelper() {
        guard !isInstallingHelper else { return }
        isInstallingHelper = true
        helperInstallMessage = nil
        NSApp.activate(ignoringOtherApps: true)
        log("Installing/updating privileged SMC helper...")
        helper.installOrUpdateHelper { [weak self] ok, msg, cancelled in
            guard let self = self else { return }
            self.isInstallingHelper = false
            self.helperInstallMessage = msg
            self.log(ok ? "Helper installed: \(msg)" : "Helper install: \(msg)")
            self.refreshHelperStatus {
                self.evaluateCharging(forceApply: true)
                if ok && self.helperStatus.isUpToDate {
                    self.sendNotification(
                        title: "BatteryNag SMC Helper Ready",
                        body: "Active via \(self.helperStatus.backend.displayName). Enforcing \(self.chargeLimit)% limit."
                    )
                } else if !ok && !cancelled {
                    NSApp.activate(ignoringOtherApps: true)
                    self.showAlert(
                        title: "Helper Installation Failed",
                        message: msg,
                        critical: false
                    )
                }
            }
        }
    }

    private func handleHelperStatus(_ st: HelperStatus) {
        var resolved = st
        // Preserve known-good helper capabilities when a command returns a transient error (e.g. clamshell_closed)
        if st.connected && st.errorMessage != nil && st.version == 0 && self.helperStatus.isUpToDate {
            resolved.version = self.helperStatus.version
            resolved.supportsPassiveInhibit = self.helperStatus.supportsPassiveInhibit
            resolved.dischargeKey = self.helperStatus.dischargeKey
            if resolved.backend == .none {
                resolved.backend = self.helperStatus.backend
            }
            resolved.inhibited = self.helperStatus.inhibited
            resolved.discharging = self.helperStatus.discharging
        }
        self.helperStatus = resolved
        self.chargeInhibited = resolved.inhibited
        self.isAdapterCutByUs = resolved.discharging

        if resolved.isUpToDate {
            if loggedHelperDisconnected {
                loggedHelperDisconnected = false
                log("SMC helper online (\(resolved.backend.displayName))")
            }
        } else if !loggedHelperDisconnected && chargeLimitEnabled {
            loggedHelperDisconnected = true
            let reason = resolved.errorMessage ?? "not installed"
            log("WARNING: SMC helper unavailable (\(reason)) — charge limit cannot be enforced in hardware")
        }
    }

    // Lightweight IOKit read — updates power snapshot, histories, and live battery %
    private func refreshPowerTelemetry() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(svc) }
        var cfProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &cfProps, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let props = cfProps?.takeRetainedValue() as NSDictionary? else { return }

        let raw       = (props["Temperature"]          as? NSNumber)?.doubleValue ?? 0
        let battMV    = (props["Voltage"]              as? NSNumber)?.doubleValue ?? 0
        let battMA    = (props["Amperage"]             as? NSNumber)?.doubleValue ??
                        (props["InstantAmperage"]      as? NSNumber)?.doubleValue ?? 0
        let liveLevel = (props["CurrentCapacity"]      as? NSNumber)?.intValue
        let adapterInfo = props["AdapterDetails"] as? [String: Any]
        let telemetry   = props["PowerTelemetryData"] as? [String: Any]
        let aWatts  = (adapterInfo?["Watts"]          as? NSNumber)?.doubleValue ?? 0
        let aMV     = (adapterInfo?["AdapterVoltage"] as? NSNumber)?.doubleValue ?? 0
        let aMA     = (adapterInfo?["Current"]        as? NSNumber)?.doubleValue ?? 0
        let sysLoadMW = (telemetry?["SystemLoad"]     as? NSNumber)?.doubleValue ?? 0

        let snap = PowerSnapshot(
            adapterWatts:    aWatts,
            adapterVolts:    aMV / 1000.0,
            adapterAmps:     aMA / 1000.0,
            systemLoadWatts: sysLoadMW / 1000.0,
            batteryVolts:    battMV / 1000.0,
            batteryAmps:     battMA / 1000.0,
            batteryFlowWatts:(battMV * battMA) / 1_000_000.0,
            timestamp: Date()
        )
        DispatchQueue.main.async {
            self.powerSnapshot = snap
            if raw > 0 {
                let tempC = raw / 100.0
                self.batteryTemperature = tempC
                self.tempHistory.append(tempC)
                if self.tempHistory.count > self.maxHistory { self.tempHistory.removeFirst() }
            }
            self.powerHistory.append(max(0, sysLoadMW / 1000.0))
            if self.powerHistory.count > self.maxHistory { self.powerHistory.removeFirst() }

            // If percentage ticked by 1% between checkInterval polls, evaluate immediately!
            if let lvl = liveLevel, lvl != self.batteryLevel {
                self.checkBattery()
            }
        }
    }

    // MARK: - Battery check
    func checkBattery() {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources  = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let first    = sources.first,
              let info     = IOPSGetPowerSourceDescription(snapshot, first)?.takeUnretainedValue() as? [String: Any]
        else { log("Could not read battery info"); return }
        let level       = info[kIOPSCurrentCapacityKey] as? Int    ?? 0
        let powerSource = info[kIOPSPowerSourceStateKey] as? String ?? ""
        let charging    = info[kIOPSIsChargingKey]      as? Bool   ?? false
        DispatchQueue.main.async {
            self.batteryLevel  = level
            self.isOnBattery   = (powerSource == kIOPSBatteryPowerValue)
            self.isCharging    = charging
            self.readBatteryMetadata()
            self.evaluateHeat()
            self.evaluateCharging(forceApply: false)
            self.evaluateSleepBehavior()

            // Suppress low-battery nags while on AC, charging, or intentionally adapter-cut above threshold
            if !self.isOnBattery || charging || self.isAdapterCutByUs || self.pendingAdapterCut {
                self.hasNaggedThisCycle = false
                return
            }
            self.evaluateLevel(level)
        }
    }

    // MARK: - IOKit metadata
    private func readBatteryMetadata() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(svc) }
        var cfProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &cfProps, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let props = cfProps?.takeRetainedValue() as NSDictionary? else { return }

        let raw       = (props["Temperature"]          as? NSNumber)?.doubleValue ?? 0
        let cycles    = (props["CycleCount"]           as? NSNumber)?.intValue    ?? 0
        let design    = (props["DesignCapacity"]       as? NSNumber)?.intValue    ?? 1
        let maxCap    = (props["AppleRawMaxCapacity"]  as? NSNumber)?.intValue    ?? design
        let nomCap    = (props["NominalChargeCapacity"] as? NSNumber)?.intValue   ?? maxCap
        let battMV    = (props["Voltage"]              as? NSNumber)?.doubleValue ?? 0
        let battMA    = (props["Amperage"]             as? NSNumber)?.doubleValue ??
                        (props["InstantAmperage"]      as? NSNumber)?.doubleValue ?? 0

        let extConn    = (props["ExternalConnected"]         as? Bool) ?? false
        let rawExtConn = (props["AppleRawExternalConnected"] as? Bool) ?? false
        let adapterInfo = props["AdapterDetails"] as? [String: Any]
        let telemetry   = props["PowerTelemetryData"] as? [String: Any]
        let aWatts  = (adapterInfo?["Watts"]          as? NSNumber)?.doubleValue ?? 0
        let aMV     = (adapterInfo?["AdapterVoltage"] as? NSNumber)?.doubleValue ?? 0
        let aMA     = (adapterInfo?["Current"]        as? NSNumber)?.doubleValue ?? 0
        let aName   = adapterInfo?["Name"]            as? String ?? ""
        let aSerial = adapterInfo?["SerialString"]    as? String ?? ""
        let sysLoadMW = (telemetry?["SystemLoad"]     as? NSNumber)?.doubleValue ?? 0

        var fedExt = false
        if let feds = props["FedDetails"] as? [[String: Any]] {
            for fed in feds {
                if ((fed["FedExternalConnected"] as? NSNumber)?.intValue ?? 0) != 0 {
                    fedExt = true
                    break
                }
            }
        }

        self.isPhysicallyPluggedIn = extConn || rawExtConn || aWatts > 0 || (self.isAdapterCutByUs && fedExt)
        if raw > 0 {
            self.batteryTemperature = raw / 100.0
        }
        self.cycleCount         = cycles
        self.designCapacity     = design
        self.maxCapacity        = maxCap
        self.nominalCapacity    = nomCap
        self.batteryHealth      = design > 0 ? min(100, max(0, Int(Double(maxCap) / Double(design) * 100))) : 100
        self.adapterName        = aName
        self.adapterWatts       = Int(aWatts)
        self.adapterVolts       = aMV / 1000.0
        self.adapterAmps        = aMA / 1000.0
        self.adapterSerial      = aSerial

        let snap = PowerSnapshot(
            adapterWatts:    aWatts,
            adapterVolts:    aMV / 1000.0,
            adapterAmps:     aMA / 1000.0,
            systemLoadWatts: sysLoadMW / 1000.0,
            batteryVolts:    battMV / 1000.0,
            batteryAmps:     battMA / 1000.0,
            batteryFlowWatts:(battMV * battMA) / 1_000_000.0,
            timestamp: Date()
        )
        self.powerSnapshot = snap
        if powerHistory.isEmpty {
            self.powerHistory.append(max(0, sysLoadMW / 1000.0))
        }
        if tempHistory.isEmpty && raw > 0 {
            self.tempHistory.append(raw / 100.0)
        }
        self.levelHistory.append(Double(batteryLevel))
        if levelHistory.count > maxHistory { levelHistory.removeFirst() }
    }

    // MARK: - Heat protection (with 1°C hysteresis to avoid flapping)
    private func evaluateHeat() {
        guard heatProtectionEnabled, (isPhysicallyPluggedIn || isAdapterCutByUs || pendingAdapterCut) else {
            if heatProtectionActive { heatProtectionActive = false }
            return
        }
        let threshold = heatProtectionActive ? (maxTemperature - 1.0) : maxTemperature
        let hot = batteryTemperature > threshold && maxTemperature > 0
        if hot && !heatProtectionActive {
            heatProtectionActive = true
            log(String(format: "Heat Protection active: %.1f°C > %.1f°C — pausing charging", batteryTemperature, maxTemperature))
            sendNotification(title: "Heat Protection",
                             body: String(format: "Charging paused — battery at %.1f°C.", batteryTemperature))
        } else if !hot && heatProtectionActive {
            heatProtectionActive = false
            log(String(format: "Heat Protection lifted (%.1f°C)", batteryTemperature))
        }
    }

    // MARK: - Charge limit & sailing mode engine
    private func persistPolicyState() {
        UserDefaults.standard.set(policyState.sailingPaused, forKey: "sailingPaused")
        sailingPaused = policyState.sailingPaused
    }

    func evaluateCharging(forceApply: Bool = false) {
        let clamshellClosed = HelperClient.readClamshellClosed()
        let adapterCutActive = isAdapterCutByUs || pendingAdapterCut
        let input = ChargePolicyInput(
            batteryLevel: batteryLevel,
            isPhysicallyPluggedIn: isPhysicallyPluggedIn || !isOnBattery,
            isAdapterCutByUs: adapterCutActive,
            isClamshellClosed: clamshellClosed,
            backend: helperStatus.backend,
            supportsActiveDischarge: helperStatus.supportsActiveDischarge,
            chargeLimitEnabled: chargeLimitEnabled,
            chargeLimit: chargeLimit,
            sailingModeEnabled: sailingModeEnabled,
            sailingLevel: sailingLevel,
            autoDischargeAboveLimit: autoDischargeAboveLimit,
            topUpActive: topUpActive,
            heatProtectionActive: heatProtectionActive
        )

        let result = ChargePolicyEngine.evaluate(input: input, state: policyState)

        let prevSailingPaused = policyState.sailingPaused
        policyState = result.nextState
        if prevSailingPaused != policyState.sailingPaused {
            persistPolicyState()
        } else if sailingPaused != policyState.sailingPaused {
            sailingPaused = policyState.sailingPaused
        }

        if result.shouldEndTopUp && topUpActive {
            topUpActive = false
        }

        clamshellGuarded = result.clamshellGuarded
        if result.clamshellGuarded && !loggedClamshellGuard {
            loggedClamshellGuard = true
            log("Clamshell mode detected — keeping adapter active to prevent forced sleep")
        } else if !result.clamshellGuarded {
            loggedClamshellGuard = false
        }

        if let msg = result.transitionLog {
            log(msg)
        }

        if !helperStatus.isUpToDate && chargeLimitEnabled && result.command != .allow {
            chargeControlStatus = helperStatus.legacyHelperDetected
                ? "Helper update required"
                : "Helper not installed"
        } else {
            chargeControlStatus = result.statusText
        }

        applyHardwareCommand(result.command, force: forceApply)
    }

    private func applyHardwareCommand(_ command: ChargeCommand, force: Bool) {
        guard helperStatus.isUpToDate else {
            // Re-probe helper occasionally in case the user just installed it via CLI
            if force || Date().timeIntervalSince(lastCommandSentAt) > 10 {
                lastCommandSentAt = Date()
                helper.queryStatus { [weak self] st in
                    guard let self = self else { return }
                    self.handleHelperStatus(st)
                    if st.isUpToDate {
                        self.evaluateCharging(forceApply: true)
                    }
                }
            }
            return
        }

        // Check whether actual hardware SMC state already matches desired command
        let hardwareMatches: Bool
        switch command {
        case .allow:
            hardwareMatches = !helperStatus.inhibited && !helperStatus.discharging
        case .inhibit:
            if helperStatus.backend.isAdapterCutoff {
                hardwareMatches = helperStatus.discharging
            } else {
                hardwareMatches = helperStatus.inhibited && !helperStatus.discharging
            }
        case .discharge:
            hardwareMatches = helperStatus.discharging
        }

        if !force && hardwareMatches && lastDesiredCommand == command {
            return
        }

        lastDesiredCommand = command
        lastCommandSentAt = Date()

        if command == .discharge || (command == .inhibit && helperStatus.backend.isAdapterCutoff) {
            pendingAdapterCut = true
        } else if command == .allow {
            pendingAdapterCut = false
        }

        let onReply: (HelperStatus) -> Void = { [weak self] st in
            guard let self = self else { return }
            self.pendingAdapterCut = false
            self.handleHelperStatus(st)
            if let err = st.errorMessage {
                self.log("SMC helper error on '\(command.rawValue)': \(err)")
            }
        }

        switch command {
        case .allow:
            helper.setAllow(completion: onReply)
        case .inhibit:
            helper.setInhibit(completion: onReply)
        case .discharge:
            helper.setDischarge(completion: onReply)
        }
    }

    // MARK: - Sleep behavior (proper IOPMAssertion, no root pmset needed)
    private func evaluateSleepBehavior() {
        let shouldPreventSleep = preventSleepUntilLimit
            && chargeLimitEnabled
            && (isPhysicallyPluggedIn || !isOnBattery)
            && !isAdapterCutByUs
            && !chargeInhibited
            && batteryLevel < chargeLimit

        if shouldPreventSleep {
            acquireSleepAssertion()
        } else if !shouldPreventSleep {
            if reenableSleepOnUnplug || !preventSleepUntilLimit || batteryLevel >= chargeLimit || !chargeLimitEnabled {
                releaseSleepAssertion()
            }
        }
    }

    private func acquireSleepAssertion() {
        guard !sleepPreventActive else { return }
        let kr = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "BatteryNag: preventing sleep until charge limit (\(chargeLimit)%) is reached" as CFString,
            &sleepPreventAssertionID
        )
        if kr == kIOReturnSuccess {
            sleepPreventActive = true
            log("Preventing sleep until \(chargeLimit)% limit reached")
        }
    }

    private func releaseSleepAssertion() {
        guard sleepPreventActive else { return }
        IOPMAssertionRelease(sleepPreventAssertionID)
        sleepPreventAssertionID = 0
        sleepPreventActive = false
        log("Sleep re-enabled")
    }

    // MARK: - Low battery / force sleep
    private func evaluateLevel(_ level: Int) {
        if level <= criticalThreshold && forceSleepEnabled {
            log("Critical: \(level)% — forcing sleep")
            if speakWarnings { synthesizer.startSpeaking("Critical battery. Sleeping now.") }
            sendNotification(title: "Critical Battery", body: "Battery at \(level)%. Sleeping now to protect the battery.")
            showAlert(title: "Critical Battery",
                      message: "Battery at \(level)%. Sleeping now to protect the battery.", critical: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.forceSleep() }
        } else if level <= warnThreshold {
            let cooldownElapsed = lastWarningTime.map { Date().timeIntervalSince($0) >= 300 } ?? true
            guard !hasNaggedThisCycle || cooldownElapsed else { return }
            hasNaggedThisCycle = true
            lastWarningTime = Date()
            log("Warning: \(level)% — connect charger")
            if speakWarnings { synthesizer.startSpeaking("Battery at \(level) percent. Connect charger.") }
            sendNotification(title: "Battery Low", body: "Battery at \(level)%. Connect charger.")
            showAlert(title: "Low Battery",
                      message: "Battery at \(level)%. Please connect the charger.", critical: false)
        }
    }

    // MARK: - Low Power Mode
    private static func readLowPowerMode() -> Bool {
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    private func applyLowPowerMode(_ on: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runPmset(["-a", "lowpowermode", on ? "1" : "0"])
            let actual = ProcessInfo.processInfo.isLowPowerModeEnabled
            DispatchQueue.main.async {
                guard let self = self else { return }
                if actual != on {
                    self.log("Low Power Mode could not be changed (requires admin privileges or System Settings)")
                    self.syncingLowPowerMode = true
                    self.lowPowerModeEnabled = actual
                    self.syncingLowPowerMode = false
                } else {
                    self.log(on ? "Low Power Mode enabled" : "Low Power Mode disabled")
                }
            }
        }
    }

    @discardableResult
    private func runPmset(_ args: [String]) -> String {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        t.arguments = args
        let pipe = Pipe(); t.standardOutput = pipe; t.standardError = Pipe()
        try? t.run(); t.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    // MARK: - Scheduled tasks
    private func runScheduledTasks() {
        let cal = Calendar.current; let now = Date()
        let weekday = cal.component(.weekday, from: now)
        let hour    = cal.component(.hour,    from: now)
        let minute  = cal.component(.minute,  from: now)
        guard minute <= 1 else { return }
        for i in scheduleTasks.indices {
            let task = scheduleTasks[i]
            let dayMatch = task.weekday == 0 || task.weekday == weekday
            guard dayMatch, task.hour == hour else { continue }
            if let last = task.lastRun, cal.isDate(last, equalTo: now, toGranularity: .hour) {
                continue
            }
            executeTask(task)
            scheduleTasks[i].lastRun = now
        }
    }

    private func executeTask(_ task: ScheduleTask) {
        let entry = "[\(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short))] Ran: \(task.name)"
        DispatchQueue.main.async { self.taskHistory.append(entry) }
        switch task.action {
        case .topUp:        DispatchQueue.main.async { self.topUpActive = true }
        case .resetLimit:   DispatchQueue.main.async { self.topUpActive = false }
        case .lowPowerOn:   DispatchQueue.main.async { self.lowPowerModeEnabled = true }
        case .lowPowerOff:  DispatchQueue.main.async { self.lowPowerModeEnabled = false }
        }
        log("Scheduled task ran: \(task.name)")
    }

    // MARK: - Task persistence
    private func saveTasks() {
        if let data = try? JSONEncoder().encode(scheduleTasks) {
            UserDefaults.standard.set(data, forKey: "scheduleTasks")
        }
    }
    private func loadTasks() -> [ScheduleTask] {
        guard let data = UserDefaults.standard.data(forKey: "scheduleTasks"),
              let tasks = try? JSONDecoder().decode([ScheduleTask].self, from: data) else { return [] }
        return tasks
    }

    // MARK: - Energy apps
    func refreshEnergyApps() {
        DispatchQueue.global(qos: .background).async {
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/bin/ps")
            t.arguments = ["-eo", "pid,comm,%cpu"]
            let pipe = Pipe(); t.standardOutput = pipe; t.standardError = Pipe()
            try? t.run(); t.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            var apps: [EnergyApp] = []
            for line in out.components(separatedBy: "\n").dropFirst() {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 3,
                      let pid = Int(parts[0]),
                      let cpu = Double(parts[parts.count - 1]),
                      cpu > 2.0 else { continue }
                let name = parts.dropFirst().dropLast().joined(separator: " ")
                let display = URL(fileURLWithPath: String(name)).lastPathComponent
                apps.append(EnergyApp(name: display, energyImpact: cpu, pid: pid))
            }
            let sorted = apps.sorted { $0.energyImpact > $1.energyImpact }.prefix(10)
            DispatchQueue.main.async { self.energyApps = Array(sorted) }
        }
    }

    // MARK: - Calibration
    func markCalibrationDone() {
        lastCalibrationDate = Date()
        log("Calibration recorded")
    }
    private func checkCalibrationReminder() {
        guard let last = lastCalibrationDate else {
            log("No calibration on record. Consider a full discharge-recharge cycle.")
            return
        }
        let days = Calendar.current.dateComponents([.day], from: last, to: Date()).day ?? 0
        if days >= calibrationReminderDays {
            log("Calibration due — last done \(days) days ago")
            sendNotification(title: "Battery Calibration Due",
                             body: "It has been \(days) days since your last calibration.")
        }
    }

    // MARK: - Helpers
    private func forceSleep() {
        runPmset(["sleepnow"])
    }
    private func showAlert(title: String, message: String, critical: Bool) {
        guard !isShowingAlert else { return }
        isShowingAlert = true
        defer { isShowingAlert = false }
        let a = NSAlert()
        a.messageText = title; a.informativeText = message
        a.alertStyle = critical ? .critical : .warning
        a.addButton(withTitle: "OK"); a.runModal()
    }
    private func sendNotification(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    func log(_ message: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let entry = "[\(f.string(from: Date()))] \(message)"
        DispatchQueue.main.async {
            self.logEntries.append(entry)
            if self.logEntries.count > 200 { self.logEntries.removeFirst() }
        }
    }

    // MARK: - Launch at Login
    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        UserDefaults.standard.set(enabled, forKey: "launchAtLogin")
        if #available(macOS 13.0, *) {
            do {
                if enabled { try SMAppService.mainApp.register() }
                else       { try SMAppService.mainApp.unregister() }
            } catch { log("Launch at login error: \(error.localizedDescription)") }
        }
    }
    func resetSettings() {
        warnThreshold = 40; criticalThreshold = 20; checkInterval = 30
        speakWarnings = true; forceSleepEnabled = true
        chargeLimitEnabled = false; chargeLimit = 80; sailingModeEnabled = false; sailingLevel = 5
        autoDischargeAboveLimit = true
        heatProtectionEnabled = true; maxTemperature = 35
        calibrationReminderDays = 30
        showPercentageInMenuBar = true
        preventSleepUntilLimit = false; reenableSleepOnUnplug = true
        topUpActive = false
        log("Settings reset to defaults")
    }

    // MARK: - URL Scheme Automation (batterynag://)
    func handleURL(_ url: URL, openSettings: @escaping () -> Void) {
        guard url.scheme?.lowercased() == "batterynag" else { return }
        let host = (url.host ?? "").lowercased()
        let pathParts = url.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }

        DispatchQueue.main.async {
            switch host {
            case "topup":
                self.topUpActive = true
                self.log("URL trigger: Top Up enabled")
            case "stoptopup":
                self.topUpActive = false
                self.log("URL trigger: Top Up stopped")
            case "lowpower":
                if pathParts.first == "on" {
                    self.lowPowerModeEnabled = true
                } else if pathParts.first == "off" {
                    self.lowPowerModeEnabled = false
                }
            case "limit":
                if let arg = pathParts.first {
                    if arg == "off" || arg == "100" {
                        self.chargeLimitEnabled = false
                        self.log("URL trigger: Charge limit disabled")
                    } else if let pct = Int(arg) {
                        let clamped = min(95, max(20, pct))
                        self.chargeLimit = clamped
                        self.chargeLimitEnabled = true
                        self.log("URL trigger: Charge limit set to \(clamped)%")
                    }
                }
            case "settings", "dashboard":
                openSettings()
            default:
                self.log("Unknown URL command: \(url.absoluteString)")
            }
        }
    }
}
