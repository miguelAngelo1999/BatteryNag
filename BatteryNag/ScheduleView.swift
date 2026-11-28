//
//  ScheduleView.swift
//  BatteryNag
//

import SwiftUI

struct ScheduleView: View {
    @EnvironmentObject private var m: BatteryMonitor
    @State private var showAdd = false
    @State private var newName = ""
    @State private var newWeekday = 2
    @State private var newHour = 7
    @State private var newAction = ScheduleTask.TaskAction.topUp

    private let weekdays = ["Daily","Sun","Mon","Tue","Wed","Thu","Fri","Sat"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Schedule").font(.largeTitle.bold())

            // Templates
            NagCard(title: "Quick Templates", icon: "sparkles", iconColor: .purple) {
                HStack(spacing: 10) {
                    templateButton("Mon Top Up", icon: "sunrise") {
                        m.scheduleTasks.append(ScheduleTask(name: "Monday Morning Top Up",
                            weekday: 2, hour: 5, action: .topUp))
                    }
                    templateButton("Daily LPM On", icon: "bolt.slash") {
                        m.scheduleTasks.append(ScheduleTask(name: "Enable Low Power Mode Daily",
                            weekday: 0, hour: 22, action: .lowPowerOn))
                    }
                    templateButton("Daily LPM Off", icon: "bolt") {
                        m.scheduleTasks.append(ScheduleTask(name: "Disable Low Power Mode Daily",
                            weekday: 0, hour: 8, action: .lowPowerOff))
                    }
                }
            }

            // Task list
            NagCard(title: "Scheduled Tasks", icon: "calendar", iconColor: .blue, trailing: {
                Button { showAdd.toggle() } label: {
                    Label(showAdd ? "Close" : "Add Task", systemImage: showAdd ? "xmark.circle" : "plus.circle")
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }) {
                if m.scheduleTasks.isEmpty {
                    Text("No tasks scheduled.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(m.scheduleTasks) { task in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.name).font(.callout.weight(.medium))
                                Text(taskDescription(task))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if let last = task.lastRun {
                                Text("Last: \(last, style: .date)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Button {
                                m.scheduleTasks.removeAll { $0.id == task.id }
                            } label: {
                                Image(systemName: "trash").foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                            .help("Delete task")
                        }
                        .padding(.vertical, 4)
                        Divider().opacity(0.5)
                    }
                }

                if showAdd {
                    addTaskForm
                }
            }

            // History
            if !m.taskHistory.isEmpty {
                NagCard(title: "Task History", icon: "clock.arrow.circlepath", iconColor: .secondary, trailing: {
                    Button("Clear") { m.taskHistory.removeAll() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(m.taskHistory.enumerated()), id: \.offset) { _, entry in
                                Text(entry)
                                    .font(.caption.monospacedDigit())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 110)
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var addTaskForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("New Task").font(.subheadline.bold())
            TextField("Task name", text: $newName)
                .textFieldStyle(.roundedBorder)
            Picker("Action", selection: $newAction) {
                ForEach(ScheduleTask.TaskAction.allCases, id: \ScheduleTask.TaskAction.self) { a in
                    Text(a.rawValue).tag(a)
                }
            }.pickerStyle(.menu)
            HStack {
                Picker("Day", selection: $newWeekday) {
                    ForEach(0..<weekdays.count, id: \.self) { i in
                        Text(weekdays[i]).tag(i)
                    }
                }.pickerStyle(.menu).frame(width: 96)
                Text("at")
                Stepper(String(format: "%02d:00", newHour), value: $newHour, in: 0...23)
            }
            HStack {
                Button("Add") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    m.scheduleTasks.append(ScheduleTask(
                        name: trimmed, weekday: newWeekday,
                        hour: newHour, action: newAction))
                    newName = ""; showAdd = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel") { showAdd = false }.buttonStyle(.bordered)
            }
        }
    }

    private func templateButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
        }.buttonStyle(.bordered).controlSize(.small)
    }

    private func taskDescription(_ task: ScheduleTask) -> String {
        let day = task.weekday == 0 ? "Daily" : ["Sun","Mon","Tue","Wed","Thu","Fri","Sat"][min(6, max(0, task.weekday - 1))]
        return String(format: "%@ at %02d:00 — %@", day, task.hour, task.action.rawValue)
    }
}
