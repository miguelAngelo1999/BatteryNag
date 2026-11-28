//
//  SettingsView.swift
//  BatteryNag
//

import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var m: BatteryMonitor
    @State private var showResetConfirm = false
    @State private var copiedLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings").font(.largeTitle.bold())

            NagCard(title: "Menu Bar", icon: "menubar.rectangle", iconColor: .blue) {
                Toggle("Show percentage in menu bar", isOn: $m.showPercentageInMenuBar)
                Toggle("Launch at login", isOn: Binding(
                    get: { m.launchAtLogin },
                    set: { m.setLaunchAtLogin($0) }
                ))
            }

            NagCard(title: "Notifications", icon: "bell.fill", iconColor: .orange) {
                Toggle("Speak warnings (text-to-speech)", isOn: $m.speakWarnings)
            }

            NagCard(title: "Reset", icon: "arrow.counterclockwise", iconColor: .red) {
                Text("Resets all BatteryNag preferences to their default values.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button("Reset All Settings") { showResetConfirm = true }
                    .buttonStyle(.bordered)
                    .foregroundColor(.red)
                    .alert("Reset All Settings?", isPresented: $showResetConfirm) {
                        Button("Cancel", role: .cancel) {}
                        Button("Reset", role: .destructive) { m.resetSettings() }
                    } message: {
                        Text("This will restore all charge limits, warnings, and menu bar options to their defaults.")
                    }
            }

            NagCard(title: "Activity Log", icon: "doc.text", iconColor: .secondary, trailing: {
                HStack(spacing: 10) {
                    Button(copiedLog ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(m.logEntries.joined(separator: "\n"), forType: .string)
                        copiedLog = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedLog = false }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(m.logEntries.isEmpty)

                    Button("Clear") { m.logEntries.removeAll() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(m.logEntries.isEmpty)
                }
            }) {
                if m.logEntries.isEmpty {
                    Text("No activity logged yet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(m.logEntries.enumerated()), id: \.offset) { _, entry in
                                Text(entry)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .lineLimit(nil)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 180)
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}
