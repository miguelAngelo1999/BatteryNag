//
//  DashboardView.swift
//  BatteryNag
//

import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var m: BatteryMonitor

    private var statusText: String {
        if m.topUpActive { return "Top Up to 100%" }
        if m.heatProtectionActive { return "Paused (Heat Protection)" }
        if m.isAdapterCutByUs { return m.sailingModeEnabled ? "Sailing (Discharging)" : "Discharging to Limit" }
        if m.chargeInhibited { return "On AC (Limit Held)" }
        if m.isCharging { return "Charging" }
        return m.isOnBattery ? "On Battery" : "On AC Power"
    }

    private var statusTint: Color {
        if m.heatProtectionActive { return .red }
        if m.isAdapterCutByUs { return .orange }
        if m.isCharging || m.topUpActive { return .blue }
        return m.isOnBattery ? .green : .blue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(alignment: .firstTextBaseline) {
                Text("Dashboard").font(.largeTitle.bold())
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(statusTint).frame(width: 8, height: 8)
                    Text("\(m.batteryLevel)% · \(statusText)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(statusTint.opacity(0.12))
                        .overlay(Capsule().stroke(statusTint.opacity(0.24), lineWidth: 0.75))
                )
            }

            HStack(alignment: .top, spacing: 14) {
                // Battery info card
                NagCard(title: "Battery", icon: "battery.100", iconColor: .green) {
                    specRow("Level",        "\(m.batteryLevel)%")
                    specRow("Health",       String(format: "%.1f%%", m.batteryHealthPercent))
                    specRow("Cycles",       "\(m.cycleCount)")
                    if m.batteryTemperature > 0 {
                        specRow("Temperature", String(format: "%.1f °C", m.batteryTemperature))
                    }
                    specRow("Design Cap.",  "\(m.designCapacity) mAh")
                    specRow("Max Cap.",     "\(m.maxCapacity) mAh")
                    specRow("Nominal Cap.", "\(m.nominalCapacity) mAh")
                    specRow("Status",       statusText)
                    if m.chargeLimitEnabled {
                        specRow("Charge Control", m.chargeControlStatus)
                    }
                }

                // Adapter info card
                NagCard(title: "Power Adapter", icon: "powerplug.fill", iconColor: .blue) {
                    if m.adapterName.isEmpty && m.adapterWatts == 0 {
                        Text(m.isAdapterCutByUs
                             ? "Adapter input paused by SMC (discharging to limit)"
                             : "Not connected")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        if !m.adapterName.isEmpty {
                            specRow("Name", m.adapterName)
                        }
                        specRow("Power",   "\(m.adapterWatts) W")
                        specRow("Voltage", String(format: "%.1f V", m.adapterVolts))
                        specRow("Current", String(format: "%.2f A", m.adapterAmps))
                        if !m.adapterSerial.isEmpty {
                            specRow("Serial", m.adapterSerial)
                        }
                    }
                }
            }

            // Power Flow
            PowerFlowView(
                snapshot: m.powerSnapshot,
                history: m.powerHistory,
                isOnBattery: m.isOnBattery,
                isAdapterCutByUs: m.isAdapterCutByUs
            )

            // Mini graphs row
            HStack(alignment: .top, spacing: 14) {
                miniGraph(title: "Battery Level", values: m.levelHistory,
                          unit: "%", color: .green)
                miniGraph(title: "Temperature", values: m.tempHistory,
                          unit: " °C", color: .orange)
                miniGraph(title: "Power Consumption", values: m.powerHistory,
                          unit: " W", color: .blue)
            }

            // Energy apps
            if !m.energyApps.isEmpty {
                NagCard(title: "Using Significant Energy", icon: "flame.fill", iconColor: .orange, trailing: {
                    Button("Refresh") { m.refreshEnergyApps() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }) {
                    ForEach(m.energyApps) { app in
                        HStack {
                            Image(systemName: "app.fill")
                                .foregroundColor(.secondary)
                                .frame(width: 16)
                            Text(app.name).font(.callout)
                            Spacer()
                            Text(String(format: "%.1f%% CPU", app.energyImpact))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func specRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundColor(.secondary)
            Spacer()
            Text(value).font(.caption.monospacedDigit()).foregroundColor(.primary)
        }
    }

    @ViewBuilder
    private func miniGraph(title: String, values: [Double], unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.weight(.medium)).foregroundColor(.secondary)
                Spacer()
                if let last = values.last {
                    Text(String(format: "%.1f%@", last, unit))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundColor(color)
                }
            }
            if values.count > 1 {
                PowerGraphView(values: values, unit: unit, color: color)
                    .frame(height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Collecting data…")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .center)
                    .background(Color.primary.opacity(0.03))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.09), lineWidth: 0.75)
                )
        )
    }
}
