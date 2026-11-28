//
//  ProtectionView.swift
//  BatteryNag
//

import SwiftUI

struct ProtectionView: View {
    @EnvironmentObject private var m: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Protection").font(.largeTitle.bold())

            NagCard(title: "Heat Protection", icon: "thermometer.medium", iconColor: .orange) {
                Toggle("Enable Heat Protection", isOn: $m.heatProtectionEnabled)
                HStack {
                    Text("Maximum temperature:")
                    Spacer()
                    Stepper(String(format: "%.0f °C", m.maxTemperature),
                            value: $m.maxTemperature, in: 25...50, step: 1)
                        .disabled(!m.heatProtectionEnabled)
                }
                if m.batteryTemperature > 0 {
                    HStack {
                        Text("Current:")
                        Spacer()
                        Text(String(format: "%.1f °C", m.batteryTemperature))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(m.heatProtectionActive ? .red : .primary)
                    }.font(.caption)
                }
                if m.heatProtectionActive {
                    Label("Charging paused — battery temperature too high.",
                          systemImage: "thermometer.high")
                        .font(.caption)
                        .foregroundColor(.red)
                }
                Text(m.helperStatus.isUpToDate
                     ? "When the battery exceeds this temperature while plugged in, BatteryNag pauses charging via the SMC helper until it cools by 1 °C."
                     : "When the battery exceeds this temperature while plugged in, BatteryNag will warn you. Install the SMC helper in Charge Control to pause charging automatically.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            NagCard(title: "Low Power Mode", icon: "bolt.slash", iconColor: .yellow) {
                Toggle("Low Power Mode", isOn: $m.lowPowerModeEnabled)
                Text("Reduces system performance and display brightness to extend battery life.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
