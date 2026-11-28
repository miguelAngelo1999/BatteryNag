//
//  PowerFlowView.swift
//  BatteryNag
//
//  Unified power flow card and rolling metric graph used in Dashboard and Energy Use.
//

import SwiftUI

struct PowerFlowView: View {
    let snapshot: PowerSnapshot?
    let history: [Double]
    var isOnBattery: Bool = false
    var isAdapterCutByUs: Bool = false

    var body: some View {
        NagCard(title: "Power Flow", icon: "bolt.horizontal.fill", iconColor: .blue) {
            if let s = snapshot {
                PowerFlowDiagram(
                    snapshot: s,
                    isOnBattery: isOnBattery,
                    isAdapterCutByUs: isAdapterCutByUs
                )
                .frame(height: 112)

                if history.count > 1 {
                    PowerGraphView(values: history, unit: " W", color: .blue)
                        .frame(height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 14) {
                    if s.adapterWatts > 0 {
                        detailPill(icon: "powerplug.fill",
                                   text: String(format: "%.0f W adapter", s.adapterWatts))
                    }
                    detailPill(icon: "cpu",
                               text: String(format: "%.1f W system", max(s.systemLoadWatts, 0)))
                    if abs(s.batteryAmps) > 0.01 {
                        let isOut = s.batteryAmps < 0
                        detailPill(icon: isOut ? "arrow.up.circle.fill" : "arrow.down.circle.fill",
                                   text: String(format: "%.2f A %@", abs(s.batteryAmps), isOut ? "out" : "in"),
                                   color: isOut ? .orange : .green)
                    }
                    Spacer()
                }
            } else {
                Text("Power telemetry unavailable")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func detailPill(icon: String, text: String, color: Color = .secondary) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundColor(color)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Rolling metric graph (supports arbitrary units & colors)
struct PowerGraphView: View {
    let values: [Double]
    var unit: String = " W"
    var color: Color = .blue

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            let rawMax = values.max() ?? 1
            let rawMin = values.min() ?? 0
            let upper = max(rawMax * 1.12, 1.0)
            let lower = max(0, min(rawMin * 0.85, rawMax - 1.0))
            let span = max(upper - lower, 1.0)
            let step = w / Double(max(values.count - 1, 1))
            let topPad: CGFloat = 10
            let drawH = max(h - topPad, 4)

            ZStack(alignment: .topLeading) {
                Path { path in
                    guard values.count > 1 else { return }
                    path.move(to: CGPoint(x: 0, y: h))
                    for (i, v) in values.enumerated() {
                        let norm = min(1.0, max(0.0, (v - lower) / span))
                        let y = h - CGFloat(norm) * drawH
                        path.addLine(to: CGPoint(x: Double(i) * step, y: y))
                    }
                    path.addLine(to: CGPoint(x: Double(values.count - 1) * step, y: h))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.03)],
                                     startPoint: .top, endPoint: .bottom))

                Path { path in
                    guard values.count > 1 else { return }
                    for (i, v) in values.enumerated() {
                        let norm = min(1.0, max(0.0, (v - lower) / span))
                        let pt = CGPoint(x: Double(i) * step, y: h - CGFloat(norm) * drawH)
                        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(color.opacity(0.88), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                Text(String(format: "%.1f%@", rawMax, unit))
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
            }
        }
        .background(Color.primary.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }
}
