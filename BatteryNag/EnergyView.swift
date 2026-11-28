//
//  EnergyView.swift
//  BatteryNag
//

import SwiftUI

struct EnergyView: View {
    @EnvironmentObject private var m: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Energy Use").font(.largeTitle.bold())

            // Live power flow
            PowerFlowView(
                snapshot: m.powerSnapshot,
                history: m.powerHistory,
                isOnBattery: m.isOnBattery,
                isAdapterCutByUs: m.isAdapterCutByUs
            )

            // High usage apps
            NagCard(title: "Apps Using Significant Energy", icon: "app.badge", iconColor: .orange, trailing: {
                Button("Refresh") { m.refreshEnergyApps() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }) {
                if m.energyApps.isEmpty {
                    Text("No apps using significant energy.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(m.energyApps) { app in
                        HStack(spacing: 8) {
                            Image(systemName: "app.fill")
                                .foregroundColor(.secondary)
                                .frame(width: 18)
                            Text(app.name).font(.callout)
                            Spacer()
                            let fraction = min(max(app.energyImpact / 100.0, 0), 1)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.primary.opacity(0.10))
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(energyColor(app.energyImpact))
                                        .frame(width: geo.size.width * fraction)
                                }
                            }
                            .frame(width: 90, height: 6)
                            Text(String(format: "%.0f%%", app.energyImpact))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    private func energyColor(_ impact: Double) -> Color {
        if impact > 50 { return .red.opacity(0.8) }
        if impact > 20 { return .orange.opacity(0.8) }
        return .blue.opacity(0.7)
    }
}
