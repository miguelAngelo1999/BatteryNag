//
//  ShortcutsView.swift
//  BatteryNag
//

import SwiftUI
import AppKit

struct ShortcutsView: View {
    @State private var copiedURL: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Shortcuts").font(.largeTitle.bold())

            Text("Automate BatteryNag using Apple Shortcuts, Raycast, Alfred, or Terminal via `open <url>`.")
                .font(.callout)
                .foregroundColor(.secondary)

            NagCard(title: "Available URL Schemes", icon: "link", iconColor: .blue) {
                urlRow("Top Up to 100%",     "batterynag://topup")
                urlRow("Stop Top Up",        "batterynag://stoptopup")
                urlRow("Set Charge Limit",   "batterynag://limit/80")
                urlRow("Disable Limit",      "batterynag://limit/off")
                urlRow("Low Power On",       "batterynag://lowpower/on")
                urlRow("Low Power Off",      "batterynag://lowpower/off")
                urlRow("Open Dashboard",     "batterynag://settings")
            }

            NagCard(title: "Quick Tips", icon: "keyboard", iconColor: .secondary) {
                tipRow("Toggle Charge Limit", "Click the Limit pill in the menu bar popover")
                tipRow("Adjust Charge Limit", "Click or drag anywhere on the charge bar")
                tipRow("Power Telemetry",     "Updates automatically every 2 seconds")
            }
        }
    }

    @ViewBuilder
    private func urlRow(_ name: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.callout)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copiedURL = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if copiedURL == value { copiedURL = nil }
                }
            } label: {
                Image(systemName: copiedURL == value ? "checkmark" : "doc.on.doc")
                    .font(.caption)
                    .foregroundColor(copiedURL == value ? .green : .secondary)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help("Copy URL")
        }
    }

    @ViewBuilder
    private func tipRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).font(.callout)
            Spacer()
            Text(value)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
