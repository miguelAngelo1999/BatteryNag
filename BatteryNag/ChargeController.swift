//
//  ChargeController.swift
//  BatteryNag
//
//  Pure, deterministic charge-limit and sailing-mode policy state machine.
//

import Foundation

struct ChargePolicyInput: Equatable {
    var batteryLevel: Int               // 0...100
    var isPhysicallyPluggedIn: Bool     // true when external AC is detected
    var isAdapterCutByUs: Bool          // true when CHIE/CH0I adapter cutoff is active
    var isClamshellClosed: Bool         // true when lid is closed
    var backend: ChargeBackend          // active SMC backend reported by helper
    var supportsActiveDischarge: Bool   // helper supports CHIE or CH0I discharge
    var chargeLimitEnabled: Bool
    var chargeLimit: Int                // 20...100
    var sailingModeEnabled: Bool
    var sailingLevel: Int               // 1...20
    var autoDischargeAboveLimit: Bool   // actively discharge when battery > chargeLimit
    var topUpActive: Bool
    var heatProtectionActive: Bool
}

struct ChargePolicyState: Equatable {
    var sailingPaused: Bool = false
    var limitHoldActive: Bool = false
}

enum ChargeCommand: String, Equatable {
    case allow      // Clear all SMC inhibit / adapter-cutoff flags
    case inhibit    // Stop charging (passive CHTE/CH0B/BCLM, or CHIE adapter cut)
    case discharge  // Explicitly cut adapter (CHIE/CH0I) to discharge down toward limit
}

struct ChargePolicyResult: Equatable {
    var command: ChargeCommand
    var nextState: ChargePolicyState
    var shouldEndTopUp: Bool = false
    var clamshellGuarded: Bool = false
    var statusText: String
    var transitionLog: String? = nil
}

enum ChargePolicyEngine {
    static let hardSafetyFloor = 20
    static let adapterModeMicroHysteresis = 2

    static func rechargeThreshold(chargeLimit: Int, sailingLevel: Int) -> Int {
        let clampedLimit = min(100, max(hardSafetyFloor, chargeLimit))
        let clampedDelta = min(20, max(1, sailingLevel))
        return max(hardSafetyFloor, clampedLimit - clampedDelta)
    }

    static func evaluate(input: ChargePolicyInput, state: ChargePolicyState) -> ChargePolicyResult {
        var next = state
        let limit = min(100, max(hardSafetyFloor, input.chargeLimit))
        let lower = rechargeThreshold(chargeLimit: limit, sailingLevel: input.sailingLevel)

        // 1. Hard safety floor: below 20% always overrides sailing & adapter cutoff.
        let atOrBelowFloor = input.batteryLevel < hardSafetyFloor ||
            (input.batteryLevel <= hardSafetyFloor &&
             (input.sailingModeEnabled || input.backend.isAdapterCutoff || input.isAdapterCutByUs || limit > hardSafetyFloor))
        if atOrBelowFloor {
            let wasPaused = state.sailingPaused || state.limitHoldActive
            let unplugged = !input.isPhysicallyPluggedIn && !input.isAdapterCutByUs
            let endTopUp = input.topUpActive && unplugged
            next.sailingPaused = false
            next.limitHoldActive = false
            let logMsg = wasPaused ? "Safety floor (\(input.batteryLevel)%): resuming charging immediately" : nil
            let text = unplugged
                ? "On battery"
                : "Charging (safety override <= \(hardSafetyFloor)%)"
            return ChargePolicyResult(
                command: .allow,
                nextState: next,
                shouldEndTopUp: endTopUp,
                statusText: text,
                transitionLog: logMsg
            )
        }

        // 2. Truly unplugged (neither AC connected nor intentionally adapter-cut by us)
        if !input.isPhysicallyPluggedIn && !input.isAdapterCutByUs {
            let endTopUp = input.topUpActive
            // Keep sailingPaused across brief unplugs if still above rechargeThreshold;
            // reset once battery drains to/below rechargeThreshold or sailing/limit is off.
            if !input.chargeLimitEnabled || !input.sailingModeEnabled || input.batteryLevel <= lower {
                next.sailingPaused = false
            }
            next.limitHoldActive = false
            return ChargePolicyResult(
                command: .allow,
                nextState: next,
                shouldEndTopUp: endTopUp,
                statusText: "On battery",
                transitionLog: endTopUp ? "Top Up ended (charger unplugged)" : nil
            )
        }

        // 3. Top Up to 100% overrides charge limit and sailing mode until unplugged
        if input.topUpActive {
            next.sailingPaused = false
            next.limitHoldActive = false
            return ChargePolicyResult(command: .allow, nextState: next, statusText: "Top Up to 100%")
        }

        // 4. Heat Protection pauses charging regardless of charge limit
        if input.heatProtectionActive {
            if input.backend.isAdapterCutoff && input.isClamshellClosed {
                return ChargePolicyResult(
                    command: .allow,
                    nextState: next,
                    clamshellGuarded: true,
                    statusText: "Heat Protection (paused: clamshell closed)"
                )
            }
            return ChargePolicyResult(
                command: .inhibit,
                nextState: next,
                statusText: "Paused (Heat Protection)"
            )
        }

        // 5. Charge limit disabled or set to 100%
        if !input.chargeLimitEnabled || limit >= 100 {
            next.sailingPaused = false
            next.limitHoldActive = false
            return ChargePolicyResult(
                command: .allow,
                nextState: next,
                statusText: input.chargeLimitEnabled ? "Limit 100%" : "Charge limit off"
            )
        }

        // 6. Charge limit enabled (< 100%) while connected to AC (or discharging via CHIE)
        if input.sailingModeEnabled {
            next.limitHoldActive = false
            var logMsg: String? = nil

            if input.batteryLevel >= limit {
                if !state.sailingPaused {
                    logMsg = "Sailing: reached \(input.batteryLevel)% (limit \(limit)%), pausing until \(lower)%"
                }
                next.sailingPaused = true
            } else if state.sailingPaused {
                if input.batteryLevel <= lower {
                    next.sailingPaused = false
                    logMsg = "Sailing: reached \(input.batteryLevel)% (<= \(lower)%), resuming charge to \(limit)%"
                } else {
                    next.sailingPaused = true
                }
            } else {
                next.sailingPaused = false
            }

            if !next.sailingPaused {
                return ChargePolicyResult(
                    command: .allow,
                    nextState: next,
                    statusText: "Sailing \(lower)%–\(limit)% (Charging)",
                    transitionLog: logMsg
                )
            }

            // Sailing is paused: decide between active discharge vs passive inhibit
            let wantDischarge = (input.batteryLevel > limit) &&
                (input.autoDischargeAboveLimit || input.backend.isAdapterCutoff) &&
                input.supportsActiveDischarge

            if wantDischarge {
                if input.isClamshellClosed {
                    if input.backend.isPassiveInhibit {
                        return ChargePolicyResult(
                            command: .inhibit,
                            nextState: next,
                            clamshellGuarded: true,
                            statusText: "Sailing \(lower)%–\(limit)% (Holding)",
                            transitionLog: logMsg
                        )
                    }
                    return ChargePolicyResult(
                        command: .allow,
                        nextState: next,
                        clamshellGuarded: true,
                        statusText: "Paused (clamshell closed)",
                        transitionLog: logMsg
                    )
                }
                return ChargePolicyResult(
                    command: .discharge,
                    nextState: next,
                    statusText: "Discharging to \(limit)% (Sailing \(lower)%–\(limit)%)",
                    transitionLog: logMsg
                )
            }

            if input.backend.isAdapterCutoff {
                if input.isClamshellClosed {
                    return ChargePolicyResult(
                        command: .allow,
                        nextState: next,
                        clamshellGuarded: true,
                        statusText: "Paused (clamshell closed)",
                        transitionLog: logMsg
                    )
                }
                return ChargePolicyResult(
                    command: .inhibit,
                    nextState: next,
                    statusText: "Sailing \(lower)%–\(limit)% (Paused)",
                    transitionLog: logMsg
                )
            }

            return ChargePolicyResult(
                command: .inhibit,
                nextState: next,
                statusText: "Sailing \(lower)%–\(limit)% (Paused)",
                transitionLog: logMsg
            )
        } else {
            // Sailing mode OFF
            next.sailingPaused = false
            var logMsg: String? = nil

            if input.backend.isAdapterCutoff {
                // Adapter-cutoff backend (CHIE/CH0I) uses a small 2% micro-hysteresis
                // when Sailing Mode is off to prevent rapid USB-C PD oscillation.
                let resumeAt = max(hardSafetyFloor, limit - adapterModeMicroHysteresis)
                if input.batteryLevel >= limit {
                    if !state.limitHoldActive {
                        logMsg = "Charge limit reached: \(input.batteryLevel)% (limit \(limit)%)"
                    }
                    next.limitHoldActive = true
                } else if state.limitHoldActive && input.batteryLevel > resumeAt {
                    next.limitHoldActive = true
                } else {
                    if state.limitHoldActive {
                        logMsg = "Below limit (\(input.batteryLevel)% <= \(resumeAt)%), resuming charge to \(limit)%"
                    }
                    next.limitHoldActive = false
                }

                if next.limitHoldActive {
                    if input.isClamshellClosed {
                        return ChargePolicyResult(
                            command: .allow,
                            nextState: next,
                            clamshellGuarded: true,
                            statusText: "Paused (clamshell closed)",
                            transitionLog: logMsg
                        )
                    }
                    let cmd: ChargeCommand = input.batteryLevel > limit ? .discharge : .inhibit
                    let text = input.batteryLevel > limit ? "Discharging to \(limit)%" : "Holding at \(limit)%"
                    return ChargePolicyResult(
                        command: cmd,
                        nextState: next,
                        statusText: text,
                        transitionLog: logMsg
                    )
                }

                return ChargePolicyResult(
                    command: .allow,
                    nextState: next,
                    statusText: "Charging to \(limit)%",
                    transitionLog: logMsg
                )
            } else {
                // Passive SMC inhibit backend (CHTE/CH0B/BCLM) or helper disconnected
                if input.batteryLevel >= limit {
                    if !state.limitHoldActive {
                        logMsg = "Charge limit reached: \(input.batteryLevel)% (limit \(limit)%)"
                    }
                    next.limitHoldActive = true

                    if input.batteryLevel > limit &&
                        input.autoDischargeAboveLimit &&
                        input.supportsActiveDischarge &&
                        !input.isClamshellClosed {
                        return ChargePolicyResult(
                            command: .discharge,
                            nextState: next,
                            statusText: "Discharging to \(limit)%",
                            transitionLog: logMsg
                        )
                    }
                    return ChargePolicyResult(
                        command: .inhibit,
                        nextState: next,
                        statusText: "Limit \(limit)% (Holding)",
                        transitionLog: logMsg
                    )
                } else {
                    if state.limitHoldActive {
                        logMsg = "Below limit (\(input.batteryLevel)% < \(limit)%), resuming charge to \(limit)%"
                    }
                    next.limitHoldActive = false
                    return ChargePolicyResult(
                        command: .allow,
                        nextState: next,
                        statusText: "Charging to \(limit)%",
                        transitionLog: logMsg
                    )
                }
            }
        }
    }
}
