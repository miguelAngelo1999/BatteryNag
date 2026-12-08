//
//  BatteryNagApp.swift
//  BatteryNag
//

import SwiftUI
import AppKit

enum NavItem: String, CaseIterable, Identifiable {
    case dashboard    = "Dashboard"
    case chargeControl = "Charge Control"
    case protection   = "Protection"
    case sleep        = "Sleep"
    case energy       = "Energy Use"
    case schedule     = "Schedule"
    case shortcuts    = "Shortcuts"
    case settings     = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard:    return "gauge.medium"
        case .chargeControl: return "bolt.badge.checkmark"
        case .protection:   return "thermometer.medium"
        case .sleep:        return "moon.zzz"
        case .energy:       return "bolt.horizontal"
        case .schedule:     return "calendar"
        case .shortcuts:    return "keyboard"
        case .settings:     return "gearshape"
        }
    }
}

@main
struct BatteryNagApp: App {
    @StateObject private var batteryMonitor = BatteryMonitor()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverWrapper(appDelegate: appDelegate)
                .environmentObject(batteryMonitor)
                .frame(width: 320)
        } label: {
            HStack(spacing: 3) {
                if let img = Self.cachedMenuBarIcon {
                    Image(nsImage: img)
                } else {
                    Image(systemName: batteryMonitor.menuBarIcon)
                }
                if batteryMonitor.showPercentageInMenuBar {
                    Text("\(batteryMonitor.batteryLevel)%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .frame(minWidth: 28, alignment: .trailing)
                }
            }
            // Static dimmed indicator during discharge (no 1Hz blink — avoids thrashing MenuBarAgent)
            .opacity(batteryMonitor.isAdapterCutByUs ? 0.65 : 1.0)
        }
        .menuBarExtraStyle(.window)

        Window("BatteryNag", id: "main") {
            MainWindow()
                .environmentObject(batteryMonitor)
                .frame(minWidth: 700, minHeight: 500)
                .onAppear {
                    appDelegate.monitor = batteryMonitor
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 820, height: 580)
    }

    private static let cachedMenuBarIcon: NSImage? = {
        guard let path = Bundle.main.resourcePath.map({ $0 + "/MenuBarIcon.png" }),
              let image = NSImage(contentsOfFile: path) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()
}

class AppDelegate: NSObject, NSApplicationDelegate {
    weak var monitor: BatteryMonitor?
    var openMainWindowAction: (() -> Void)?
    private var fallbackWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let monitor = monitor ?? BatteryMonitor.shared else { return }
        for url in urls {
            monitor.handleURL(url) { [weak self] in
                self?.showMainWindow(monitor: monitor)
            }
        }
    }

    func showMainWindow(monitor: BatteryMonitor) {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.title == "BatteryNag" || $0.identifier?.rawValue == "main" }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        if let openAction = openMainWindowAction {
            openAction()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.activate(ignoringOtherApps: true)
                for w in NSApp.windows where w.title == "BatteryNag" || w.identifier?.rawValue == "main" {
                    w.makeKeyAndOrderFront(nil)
                }
            }
            return
        }
        let host = NSHostingController(rootView: MainWindow().environmentObject(monitor))
        let win = NSWindow(contentViewController: host)
        win.title = "BatteryNag"
        win.identifier = NSUserInterfaceItemIdentifier("main")
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.setContentSize(NSSize(width: 820, height: 580))
        win.minSize = NSSize(width: 700, height: 500)
        win.center()
        win.makeKeyAndOrderFront(nil)
        fallbackWindow = win
    }
}

// Wrapper that opens the main settings window
struct MenuBarPopoverWrapper: View {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var m: BatteryMonitor

    var body: some View {
        MenuBarPopover(openSettings: {
            openWindow(id: "main")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.activate(ignoringOtherApps: true)
                for w in NSApp.windows where w.title == "BatteryNag" || w.identifier?.rawValue == "main" {
                    w.makeKeyAndOrderFront(nil)
                }
            }
        })
        .environmentObject(m)
        .onAppear {
            appDelegate.monitor = m
            appDelegate.openMainWindowAction = { openWindow(id: "main") }
        }
    }
}
