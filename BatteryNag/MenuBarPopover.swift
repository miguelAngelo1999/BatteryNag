//
//  MenuBarPopover.swift
//  BatteryNag
//
import SwiftUI

struct MenuBarPopover: View {
    @EnvironmentObject private var m: BatteryMonitor
    var openSettings: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if m.chargeLimitEnabled && !m.helperStatus.isUpToDate {
                helperBanner
            }
            ChargeBar()
                .environmentObject(m)
                .padding(.horizontal, 12)
                .padding(.bottom, 5)
            statusSubtitleRow
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            PowerFlowDiagram(snapshot: m.powerSnapshot,
                             isOnBattery: m.isOnBattery,
                             isAdapterCutByUs: m.isAdapterCutByUs)
                .frame(height: 112)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            Divider()
                .opacity(0.45)
                .padding(.horizontal, 12)
            statusRow
        }
        .background(.regularMaterial)
    }

    private var helperBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.caption2)
            Text(m.helperStatus.legacyHelperDetected ? "SMC helper update needed" : "SMC helper required")
                .font(.system(size: 11, weight: .medium))
            Spacer()
            Button(m.isInstallingHelper ? "Installing…" : (m.helperStatus.legacyHelperDetected ? "Update" : "Install")) {
                m.installOrUpdateHelper()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.mini)
            .disabled(m.isInstallingHelper)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.orange.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var limitPillText: String {
        guard m.chargeLimitEnabled else { return "Limit: Off" }
        return m.sailingModeEnabled
            ? "Sail: \(m.rechargeThreshold)–\(m.chargeLimit)%"
            : "Limit: \(m.chargeLimit)%"
    }

    private var limitPillTint: Color {
        guard m.chargeLimitEnabled else { return Color.primary.opacity(0.08) }
        if m.isAdapterCutByUs { return Color.orange.opacity(0.20) }
        return Color.blue.opacity(0.18)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                m.chargeLimitEnabled.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(m.chargeLimitEnabled ? (m.isAdapterCutByUs ? Color.orange : Color.blue) : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(limitPillText)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(limitPillTint)
                        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.75))
                )
            }
            .buttonStyle(.plain)
            .help("Click to toggle charge limit")

            Spacer()

            Button {
                m.topUpActive.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(m.topUpActive ? "Stop Top Up" : "Top Up")
                    Image(systemName: m.topUpActive ? "xmark.circle.fill" : "plus.circle.fill")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(m.topUpActive ? .red : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(m.topUpActive ? Color.red.opacity(0.16) : Color.primary.opacity(0.08))
                        .overlay(Capsule().stroke(m.topUpActive ? Color.red.opacity(0.30) : Color.primary.opacity(0.10), lineWidth: 0.75))
                )
            }
            .buttonStyle(.plain)
            .help(m.topUpActive ? "Stop charging to 100%" : "Temporarily charge to 100%")

            Button {
                openSettings()
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10), lineWidth: 0.75))
                    )
            }
            .buttonStyle(.plain)
            .help("Open Dashboard & Settings")
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var statusSubtitleRow: some View {
        HStack(spacing: 6) {
            Text(m.chargeLimitEnabled ? m.chargeControlStatus : powerLabel)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(m.heatProtectionActive ? .red : .secondary)
                .lineLimit(1)
            Spacer()
            Text("Drag bar to set limit")
                .font(.system(size: 10))
                .foregroundColor(Color.secondary.opacity(0.7))
        }
    }

    private var powerLabel: String {
        if m.topUpActive { return "Top Up" }
        if m.heatProtectionActive { return "Heat Guard" }
        if m.isAdapterCutByUs { return m.sailingModeEnabled ? "Sailing" : "Discharging" }
        if m.chargeInhibited { return "Limit Held" }
        if m.isCharging { return "Charging" }
        return m.isOnBattery ? "On Battery" : "On AC"
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            metricBadge(icon: m.menuBarIcon, text: powerLabel, color: .secondary)
            metricBadge(icon: "heart.fill", text: "\(m.batteryHealth)%", color: .secondary)
            metricBadge(icon: "arrow.clockwise", text: "\(m.cycleCount)", color: .secondary)
            if m.batteryTemperature > 0 {
                metricBadge(icon: "thermometer.medium",
                            text: String(format: "%.0f°C", m.batteryTemperature),
                            color: m.heatProtectionActive ? .red : .secondary)
            }
            Spacer(minLength: 4)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .help("Quit BatteryNag")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func metricBadge(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundColor(color)
    }
}

// MARK: - Charge bar — tap or drag to set charge limit
struct ChargeBar: View {
    @EnvironmentObject private var m: BatteryMonitor
    @State private var isDragging = false
    @State private var dragPercent: Int = 80

    private var fillColors: [Color] {
        if m.heatProtectionActive {
            return [Color(red: 0.92, green: 0.28, blue: 0.22), Color(red: 0.96, green: 0.42, blue: 0.24)]
        }
        if m.isOnBattery && !m.isAdapterCutByUs {
            return [Color(red: 0.16, green: 0.74, blue: 0.34), Color(red: 0.24, green: 0.82, blue: 0.44)]
        }
        if m.isAdapterCutByUs {
            return [Color(red: 0.95, green: 0.54, blue: 0.12), Color(red: 0.98, green: 0.65, blue: 0.20)]
        }
        return [Color(red: 0.16, green: 0.48, blue: 0.98), Color(red: 0.28, green: 0.62, blue: 1.0)]
    }

    private var leadingIcon: String {
        if m.isAdapterCutByUs { return "arrow.down.circle.fill" }
        if m.isOnBattery { return "battery.100" }
        return "powerplug.fill"
    }

    private var stateBadgeIcon: String? {
        if m.isCharging { return "bolt.fill" }
        if m.chargeInhibited || m.heatProtectionActive { return "pause.fill" }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = geo.size.height
            let lf = CGFloat(min(100, max(0, m.batteryLevel))) / 100.0
            let displayLimit = isDragging ? dragPercent : (m.chargeLimitEnabled ? m.chargeLimit : 100)
            let xf = CGFloat(displayLimit) / 100.0
            let sailingLow = ChargePolicyEngine.rechargeThreshold(chargeLimit: displayLimit, sailingLevel: m.sailingLevel)
            let lowF = CGFloat(sailingLow) / 100.0

            ZStack(alignment: .leading) {
                // Track
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.primary.opacity(0.10))

                // Level fill
                Rectangle()
                    .fill(LinearGradient(colors: fillColors, startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * lf, height: h)

                // Sailing band highlight
                if m.chargeLimitEnabled && m.sailingModeEnabled && displayLimit < 100 && sailingLow < displayLimit {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: max(2, w * (xf - lowF)), height: h)
                        .offset(x: w * lowF)

                    Path { p in
                        p.move(to: CGPoint(x: w * lowF, y: 6))
                        p.addLine(to: CGPoint(x: w * lowF, y: h - 6))
                    }
                    .stroke(Color.white.opacity(0.55),
                            style: StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                }

                // Limit tick — always show when limit < 100
                if displayLimit < 100 {
                    Path { p in
                        p.move(to: CGPoint(x: w * xf, y: 4))
                        p.addLine(to: CGPoint(x: w * xf, y: h - 4))
                    }
                    .stroke(Color.white.opacity(isDragging ? 1.0 : 0.88),
                            style: StrokeStyle(lineWidth: isDragging ? 2.5 : 2, dash: [4, 3]))
                }

                // Leading icons & trailing live percentage
                HStack {
                    HStack(spacing: 4) {
                        Image(systemName: leadingIcon)
                            .font(.system(size: 12, weight: .semibold))
                        if let badge = stateBadgeIcon {
                            Image(systemName: badge)
                                .font(.system(size: 9, weight: .bold))
                        }
                    }
                    .foregroundColor(lf > 0.16 ? .white : .primary)
                    .shadow(color: lf > 0.16 ? .black.opacity(0.25) : .clear, radius: 1, y: 0.5)

                    Spacer()

                    if !isDragging {
                        Text("\(m.batteryLevel)%")
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundColor(lf > 0.80 ? .white : .primary)
                            .shadow(color: lf > 0.80 ? .black.opacity(0.25) : .clear, radius: 1, y: 0.5)
                    }
                }
                .padding(.horizontal, 12)

                // Percentage bubble while dragging (including 100% / Off)
                if isDragging {
                    let bubbleText = dragPercent >= 100 ? "Off" : "\(dragPercent)%"
                    Text(bubbleText)
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.78)))
                        .offset(x: min(max(w * xf - 22, 6), w - 50), y: 0)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
            // Drag gesture to set limit (commit on end so SMC isn't hammered every pixel)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { val in
                        isDragging = true
                        let raw = val.location.x / w * 100
                        dragPercent = min(100, max(20, Int((raw / 5).rounded()) * 5))
                    }
                    .onEnded { _ in
                        isDragging = false
                        if dragPercent >= 100 {
                            m.chargeLimitEnabled = false
                        } else {
                            m.chargeLimit = dragPercent
                            if !m.chargeLimitEnabled {
                                m.chargeLimitEnabled = true
                            }
                        }
                    }
            )
            // Tap anywhere to set limit directly
            .onTapGesture { loc in
                let raw = loc.x / w * 100
                let snapped = min(100, max(20, Int((raw / 5).rounded()) * 5))
                if snapped >= 100 {
                    m.chargeLimitEnabled = false
                } else {
                    m.chargeLimit = snapped
                    if !m.chargeLimitEnabled {
                        m.chargeLimitEnabled = true
                    }
                }
            }
        }
        .frame(height: 38)
        .onAppear { dragPercent = m.chargeLimit }
    }
}

// MARK: - Power flow diagram (accurate single & split AlDente-style pipes)
struct PowerFlowDiagram: View {
    let snapshot: PowerSnapshot?
    let isOnBattery: Bool
    var isAdapterCutByUs: Bool = false

    private enum FlowMode {
        case acSingle(adapterW: Double, systemW: Double)
        case batterySingle(dischargeW: Double, isSailingCut: Bool)
        case acChargingSplit(adapterW: Double, battW: Double, systemW: Double)
        case dualSourceConverge(battW: Double, adapterSupplyW: Double, adapterRatedW: Double)
    }

    private func computeMode(_ s: PowerSnapshot) -> FlowMode {
        let sysW = max(s.systemLoadWatts, 0)
        let battW = abs(s.batteryFlowWatts)
        let battAmps = s.batteryAmps
        let hasAdapter = !isOnBattery && !isAdapterCutByUs && s.adapterWatts >= 0.5

        if !hasAdapter {
            let drawW = battW > 0.2 ? battW : sysW
            return .batterySingle(dischargeW: drawW, isSailingCut: isAdapterCutByUs)
        }
        if battAmps >= 0.08 && battW >= 0.4 {
            return .acChargingSplit(adapterW: s.adapterWatts, battW: battW, systemW: max(sysW, 0.5))
        }
        if battAmps <= -0.08 && battW >= 0.4 {
            let adapterSupply = max(sysW - battW, 0.5)
            return .dualSourceConverge(battW: battW, adapterSupplyW: adapterSupply, adapterRatedW: s.adapterWatts)
        }
        return .acSingle(adapterW: s.adapterWatts, systemW: sysW)
    }

    var body: some View {
        let s = snapshot ?? PowerSnapshot(adapterWatts: 0, adapterVolts: 0, adapterAmps: 0,
                                          systemLoadWatts: 0, batteryVolts: 0, batteryAmps: 0,
                                          batteryFlowWatts: 0, timestamp: Date())
        switch computeMode(s) {
        case .acSingle(let adapterW, let systemW):
            SinglePipeFlow(
                leftIcon: "powerplug.fill",
                leftLabel: adapterW > 0 ? String(format: "%.0fW", adapterW) : nil,
                leftColor: .secondary,
                pipeWatts: systemW,
                pipeTint: .blue,
                rightIcon: "laptopcomputer",
                rightColor: .blue
            )
        case .batterySingle(let dischargeW, let isSailingCut):
            SinglePipeFlow(
                leftIcon: isSailingCut ? "arrow.down.circle.fill" : "battery.75",
                leftLabel: isSailingCut ? "Sail" : "Batt",
                leftColor: isSailingCut ? .orange : .green,
                pipeWatts: dischargeW,
                pipeTint: isSailingCut ? .orange : .green,
                rightIcon: "laptopcomputer",
                rightColor: .blue
            )
        case .acChargingSplit(let adapterW, let battW, let systemW):
            SplitChargingPipeFlow(adapterW: adapterW, battW: battW, systemW: systemW)
        case .dualSourceConverge(let battW, let adapterSupplyW, let adapterRatedW):
            DualSourcePipeFlow(battW: battW, adapterSupplyW: adapterSupplyW, adapterRatedW: adapterRatedW)
        }
    }
}

// MARK: - Shared adaptive glass node card
private struct FlowNodeCard: View {
    let icon: String
    let label: String?
    let color: Color
    var cornerRadius: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.primary.opacity(0.065))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                )
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(color)
                if let label = label {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

// MARK: - Single wide pipe (AC passthrough or pure battery discharge)
private struct SinglePipeFlow: View {
    let leftIcon: String
    let leftLabel: String?
    let leftColor: Color
    let pipeWatts: Double
    let pipeTint: Color
    let rightIcon: String
    let rightColor: Color

    private let nodeW: CGFloat = 58
    private let gap: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pipeW = max(w - (nodeW * 2) - (gap * 2), 40)

            HStack(spacing: gap) {
                FlowNodeCard(icon: leftIcon, label: leftLabel, color: leftColor)
                    .frame(width: nodeW, height: h)

                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(
                            LinearGradient(
                                colors: [pipeTint.opacity(0.12), Color.primary.opacity(0.065)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                        )
                    Text(String(format: "%.1f W", max(pipeWatts, 0)))
                        .font(.system(size: 21, weight: .bold).monospacedDigit())
                        .foregroundColor(.primary)
                }
                .frame(width: pipeW, height: h)

                FlowNodeCard(icon: rightIcon, label: nil, color: rightColor)
                    .frame(width: nodeW, height: h)
            }
            .frame(width: w, height: h)
        }
    }
}

// MARK: - Adapter splitting to Battery (top) + System (bottom) while charging
private struct SplitChargingPipeFlow: View {
    let adapterW: Double
    let battW: Double
    let systemW: Double

    private let nodeW: CGFloat = 58
    private let gap: CGFloat = 6
    private let vgap: CGFloat = 6

    private var topFrac: CGFloat {
        let total = max(battW + systemW, 0.1)
        return min(0.64, max(0.36, CGFloat(battW / total)))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pipeW = max(w - (nodeW * 2) - (gap * 2), 40)
            let availH = max(h - vgap, 20)
            let topH = availH * topFrac
            let botH = availH - topH

            HStack(spacing: gap) {
                FlowNodeCard(
                    icon: "powerplug.fill",
                    label: adapterW > 0 ? String(format: "%.0fW", adapterW) : nil,
                    color: .secondary
                )
                .frame(width: nodeW, height: h)

                VStack(spacing: vgap) {
                    taperedPipe(watts: battW, tint: .green, taperRight: false)
                        .frame(width: pipeW, height: topH)
                    taperedPipe(watts: systemW, tint: .blue, taperRight: false)
                        .frame(width: pipeW, height: botH)
                }

                VStack(spacing: vgap) {
                    FlowNodeCard(icon: "battery.100.bolt", label: nil, color: .green, cornerRadius: 10)
                        .frame(width: nodeW, height: topH)
                    FlowNodeCard(icon: "laptopcomputer", label: nil, color: .blue, cornerRadius: 10)
                        .frame(width: nodeW, height: botH)
                }
            }
            .frame(width: w, height: h)
        }
    }

    @ViewBuilder
    private func taperedPipe(watts: Double, tint: Color, taperRight: Bool) -> some View {
        ZStack {
            TaperedPipeShape(taperRight: taperRight)
                .fill(
                    LinearGradient(
                        colors: [Color.primary.opacity(0.06), tint.opacity(0.14)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay(
                    TaperedPipeShape(taperRight: taperRight)
                        .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                )
            Text(String(format: "%.1f W", watts))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundColor(.primary)
        }
    }
}

// MARK: - Dual source: Battery (top-left) + Adapter (bottom-left) converging to System (right)
private struct DualSourcePipeFlow: View {
    let battW: Double
    let adapterSupplyW: Double
    let adapterRatedW: Double

    private let nodeW: CGFloat = 58
    private let gap: CGFloat = 6
    private let vgap: CGFloat = 6

    private var topFrac: CGFloat {
        let total = max(battW + adapterSupplyW, 0.1)
        return min(0.64, max(0.36, CGFloat(battW / total)))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pipeW = max(w - (nodeW * 2) - (gap * 2), 40)
            let availH = max(h - vgap, 20)
            let topH = availH * topFrac
            let botH = availH - topH

            HStack(spacing: gap) {
                VStack(spacing: vgap) {
                    FlowNodeCard(icon: "battery.75", label: nil, color: .orange, cornerRadius: 10)
                        .frame(width: nodeW, height: topH)
                    FlowNodeCard(
                        icon: "powerplug.fill",
                        label: adapterRatedW > 0 ? String(format: "%.0fW", adapterRatedW) : nil,
                        color: .secondary,
                        cornerRadius: 10
                    )
                    .frame(width: nodeW, height: botH)
                }

                VStack(spacing: vgap) {
                    taperedPipe(watts: battW, tint: .orange)
                        .frame(width: pipeW, height: topH)
                    taperedPipe(watts: adapterSupplyW, tint: .blue)
                        .frame(width: pipeW, height: botH)
                }

                FlowNodeCard(icon: "laptopcomputer", label: nil, color: .blue)
                    .frame(width: nodeW, height: h)
            }
            .frame(width: w, height: h)
        }
    }

    @ViewBuilder
    private func taperedPipe(watts: Double, tint: Color) -> some View {
        ZStack {
            TaperedPipeShape(taperRight: true)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.14), Color.primary.opacity(0.06)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay(
                    TaperedPipeShape(taperRight: true)
                        .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                )
            Text(String(format: "%.1f W", watts))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundColor(.primary)
        }
    }
}

// MARK: - Smooth tapered capsule pipe shape (safe for any aspect ratio)
struct TaperedPipeShape: Shape {
    var taperRight: Bool = true
    var narrowHeightFrac: CGFloat = 0.44

    func path(in rect: CGRect) -> Path {
        guard rect.width > 4, rect.height > 4 else {
            return Path(roundedRect: rect, cornerRadius: 6)
        }
        let w = rect.width
        let h = rect.height
        let my = rect.midY

        let wideR = min(h / 2, w * 0.28)
        let narrowR = min((h * narrowHeightFrac) / 2, w * 0.22)

        let lR = taperRight ? wideR : narrowR
        let rR = taperRight ? narrowR : wideR

        let lCX = rect.minX + lR
        let rCX = max(lCX + 2, rect.maxX - rR)
        let midX = (lCX + rCX) / 2

        let lTop = my - lR
        let lBot = my + lR
        let rTop = my - rR
        let rBot = my + rR

        var p = Path()
        p.move(to: CGPoint(x: lCX, y: lTop))
        p.addCurve(to: CGPoint(x: rCX, y: rTop),
                   control1: CGPoint(x: midX, y: lTop),
                   control2: CGPoint(x: midX, y: rTop))
        p.addArc(center: CGPoint(x: rCX, y: my), radius: rR,
                 startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addCurve(to: CGPoint(x: lCX, y: lBot),
                   control1: CGPoint(x: midX, y: rBot),
                   control2: CGPoint(x: midX, y: lBot))
        p.addArc(center: CGPoint(x: lCX, y: my), radius: lR,
                 startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: false)
        p.closeSubpath()
        return p
    }
}
