//
//  SleepView.swift
//  BatteryNag
//

import SwiftUI

struct SleepView: View {
    @EnvironmentObject private var m: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Sleep Behavior").font(.largeTitle.bold())

            NagCard(title: "Sleep During Charging", icon: "moon.zzz.fill", iconColor: .indigo) {
                Toggle("Prevent sleep until charge limit reached", isOn: $m.preventSleepUntilLimit)
                Toggle("Re-enable sleep when unplugged", isOn: $m.reenableSleepOnUnplug)
                if m.sleepPreventActive {
                    HStack(spacing: 6) {
                        Circle().fill(Color.indigo).frame(width: 7, height: 7)
                        Text("Keeping Mac awake until \(m.chargeLimit)% limit is reached")
                            .font(.caption)
                            .foregroundColor(.indigo)
                    }
                }
                Text("When enabled, your Mac stays awake until the charge limit is reached. Sleep is restored automatically when the charger is unplugged.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            NagCard(title: "Check Interval", icon: "clock", iconColor: .blue) {
                HStack {
                    Text("Check battery every:")
                    Spacer()
                    Stepper("\(m.checkInterval)s",
                            value: $m.checkInterval, in: 10...300, step: 10)
                }
                Text("How often BatteryNag checks thresholds and warnings. Power telemetry updates every 2 seconds independently.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
