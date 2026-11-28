//
//  MainWindow.swift
//  BatteryNag
//

import SwiftUI

struct MainWindow: View {
    @EnvironmentObject private var m: BatteryMonitor
    @State private var selection: NavItem = .dashboard

    var body: some View {
        NavigationSplitView {
            List(NavItem.allCases, selection: $selection) { item in
                Label(item.rawValue, systemImage: item.icon)
                    .padding(.vertical, 2)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch selection {
                    case .dashboard:     DashboardView()
                    case .chargeControl: ChargeControlView()
                    case .protection:    ProtectionView()
                    case .sleep:         SleepView()
                    case .energy:        EnergyView()
                    case .schedule:      ScheduleView()
                    case .shortcuts:     ShortcutsView()
                    case .settings:      SettingsView()
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .environmentObject(m)
    }
}

// MARK: - Shared cohesive card style (adaptive for Light & Dark Mode)
struct NagCard<Trailing: View, Content: View>: View {
    let title: String
    let icon: String
    var iconColor: Color = .accentColor
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(title: String,
         icon: String,
         iconColor: Color = .accentColor,
         @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.trailing = trailing
        self.content = content
    }

    init(title: String,
         icon: String,
         iconColor: Color = .accentColor,
         @ViewBuilder content: @escaping () -> Content) where Trailing == EmptyView {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.trailing = { EmptyView() }
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(iconColor)
                Text(title)
                    .font(.headline)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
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
