//
//  ChargeControlView.swift
//  BatteryNag
//
//  UI for Charge Limit, Sailing Mode, SMC helper status, Top Up, Calibration, and Low Battery Warnings.
//

import SwiftUI

struct ChargeControlView: View {
    @EnvironmentObject private var m: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Charge Control").font(.largeTitle.bold())

            // SMC Helper status card
            helperStatusCard

            // Charge limit
            NagCard(title: "Charge Limit", icon: "bolt.badge.checkmark", iconColor: .blue) {
                Toggle("Enable charge limit", isOn: $m.chargeLimitEnabled)
                HStack {
                    Text("Maximum charge:")
                    Spacer()
                    Stepper("\(m.chargeLimit)%", value: $m.chargeLimit, in: 20...100, step: 5)
                        .disabled(!m.chargeLimitEnabled)
                }
                if m.chargeLimitEnabled {
                    // Visual bar showing battery level, sailing range, and charge limit
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        let limFrac = CGFloat(m.chargeLimit) / 100.0
                        let lowFrac = CGFloat(m.rechargeThreshold) / 100.0
                        let lvlFrac = CGFloat(min(100, max(0, m.batteryLevel))) / 100.0
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.10))
                                .frame(height: 10)
                            Capsule()
                                .fill(Color.green.opacity(0.65))
                                .frame(width: w * limFrac, height: 10)
                            if m.sailingModeEnabled && m.chargeLimit > m.rechargeThreshold {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.blue.opacity(0.5))
                                    .frame(width: max(2, w * (limFrac - lowFrac)), height: 10)
                                    .offset(x: w * lowFrac)
                            }
                            // Current level marker
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: 2.5, height: 14)
                                .offset(x: max(0, min(w - 2.5, w * lvlFrac - 1.25)))
                        }
                    }
                    .frame(height: 14)

                    HStack {
                        Text("Status: \(m.chargeControlStatus)")
                            .font(.caption.weight(.medium))
                            .foregroundColor(m.helperStatus.isUpToDate ? .secondary : .orange)
                        Spacer()
                        Text("Current: \(m.batteryLevel)%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }

                    if m.helperStatus.supportsActiveDischarge && m.helperStatus.supportsPassiveInhibit {
                        Toggle("Auto-discharge when above limit", isOn: $m.autoDischargeAboveLimit)
                            .font(.callout)
                    }
                }
            }

            // Sailing mode
            NagCard(title: "Sailing Mode", icon: "wave.3.forward", iconColor: .teal) {
                Toggle("Enable Sailing Mode", isOn: $m.sailingModeEnabled)
                    .disabled(!m.chargeLimitEnabled)
                HStack {
                    Text("Sailing level:")
                    Spacer()
                    Stepper("\(m.sailingLevel)%", value: $m.sailingLevel, in: 1...20, step: 1)
                        .disabled(!m.chargeLimitEnabled || !m.sailingModeEnabled)
                }
                if m.chargeLimitEnabled && m.sailingModeEnabled {
                    Text("Charges to \(m.chargeLimit)%, pauses until \(m.rechargeThreshold)%, then charges back to \(m.chargeLimit)%.")
                        .font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(m.sailingPaused ? Color.blue : Color.green)
                            .frame(width: 7, height: 7)
                        Text(m.sailingPaused
                             ? "Sailing paused — waiting to reach \(m.rechargeThreshold)%"
                             : "Charging toward \(m.chargeLimit)%")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Text("Below 20%, Sailing Mode is overridden and charging resumes immediately.")
                        .font(.caption2).foregroundColor(Color.secondary.opacity(0.75))
                }
            }

            // Top Up
            NagCard(title: "Top Up", icon: "arrow.up.circle.fill", iconColor: .blue) {
                Text("Temporarily charges to 100% regardless of the charge limit until unplugged.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button(m.topUpActive ? "Stop Top Up" : "Top Up to 100%") {
                        m.topUpActive.toggle()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(m.topUpActive ? .red : .blue)
                    if m.topUpActive {
                        Label("Top Up active", systemImage: "arrow.up.circle.fill")
                            .font(.caption).foregroundColor(.blue)
                    }
                }
            }

            // Calibration
            NagCard(title: "Calibration", icon: "slider.horizontal.3", iconColor: .purple) {
                Text("Calibration fixes battery gauge accuracy by running a full discharge-recharge cycle. Run this if your Mac shuts down unexpectedly at a high percentage.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    VStack(alignment: .leading) {
                        if let last = m.lastCalibrationDate {
                            Label("Last: \(last, style: .date)", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundColor(.green)
                        } else {
                            Label("Never calibrated", systemImage: "exclamationmark.circle")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                    Spacer()
                    Button("Mark Done") { m.markCalibrationDone() }.buttonStyle(.bordered)
                }
                HStack {
                    Text("Remind every:")
                    Spacer()
                    Stepper("\(m.calibrationReminderDays) days",
                            value: $m.calibrationReminderDays, in: 7...90, step: 7)
                }
            }

            // Warning thresholds
            NagCard(title: "Low Battery Warnings", icon: "exclamationmark.triangle.fill", iconColor: .orange) {
                HStack {
                    Text("Warn at:")
                    Spacer()
                    Stepper("\(m.warnThreshold)%", value: $m.warnThreshold, in: 10...80, step: 5)
                }
                HStack {
                    Text("Force sleep at:")
                    Spacer()
                    Stepper("\(m.criticalThreshold)%", value: $m.criticalThreshold, in: 5...50, step: 5)
                }
                Toggle("Speak warnings",        isOn: $m.speakWarnings)
                Toggle("Force sleep at critical", isOn: $m.forceSleepEnabled)
            }
        }
    }

    @ViewBuilder
    private var helperStatusCard: some View {
        let ok = m.helperStatus.isUpToDate
        NagCard(
            title: "Hardware Control Helper",
            icon: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
            iconColor: ok ? .green : .orange,
            trailing: {
                Button("Refresh") { m.refreshHelperStatus() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        ) {
            if ok {
                Label("Active — \(m.helperStatus.backend.displayName)", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundColor(.green)
                if m.helperStatus.backend.isAdapterCutoff {
                    Text("Your macOS version gates direct charge-inhibit SMC keys, so BatteryNag uses SMC Adapter Mode (CHIE) to discharge down to your limit and sail between thresholds. Automatically pauses if the lid closes (clamshell) or battery reaches 20%.")
                        .font(.caption2).foregroundColor(.secondary)
                }
                if m.clamshellGuarded {
                    Label("Clamshell mode detected — adapter cutoff paused to prevent sleep.",
                          systemImage: "laptopcomputer.slash")
                        .font(.caption).foregroundColor(.orange)
                }
            } else {
                Label(m.helperStatus.legacyHelperDetected
                      ? "Outdated helper installed — update required to enforce charge limits."
                      : "Privileged SMC helper not installed — charge limits cannot stop charging without it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.orange)
                if let err = m.helperStatus.errorMessage {
                    Text(err).font(.caption2).foregroundColor(.secondary)
                }
                HStack(spacing: 10) {
                    Button(m.isInstallingHelper ? "Installing…" : (m.helperStatus.legacyHelperDetected ? "Update SMC Helper" : "Install SMC Helper")) {
                        m.installOrUpdateHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.isInstallingHelper)

                    Button("Re-check") { m.refreshHelperStatus() }
                        .buttonStyle(.bordered)
                }
                if let msg = m.helperInstallMessage {
                    Text(msg)
                        .font(.caption2.monospaced())
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}
