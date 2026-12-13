import Charts
import SwiftUI

struct StatsView: View {
    let coordinator: BuddyCoordinator

    var body: some View {
        let stats = FocusStatistics.compute(sessions: coordinator.store.data.sessions,
                                            tasks: coordinator.store.data.tasks, now: .now)
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                tile("Focus today", stats.todayFocusMinutes.minutesText, "timer")
                tile("Streak", stats.currentStreak == 1 ? "1 day" : "\(stats.currentStreak) days", "flame")
                tile("Tasks today", "\(stats.todayTasksCompleted)", "checkmark.circle")
                tile("Sessions today", "\(stats.todaySessions)", "circle.circle")
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("This week")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    Spacer()
                    Text(stats.weekFocusMinutes.minutesText)
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Chart(stats.week) { day in
                    BarMark(x: .value("Day", day.day, unit: .day),
                            y: .value("Minutes", day.focusMinutes))
                        .foregroundStyle(Theme.accent)
                        .cornerRadius(4)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.narrow))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel { if let m = value.as(Int.self) { Text("\(m)m") } }
                    }
                }
                .frame(height: 120)
                if stats.weekFocusMinutes == 0 {
                    Text("Finish a focus session to start your chart.")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
            }
            .glassCard()

            HStack {
                Label("All time \(stats.totalFocusMinutes.minutesText)", systemImage: "sum")
                Spacer()
                Label("Best streak \(stats.bestStreak)", systemImage: "trophy")
            }
            .font(.system(.caption, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
    }

    private func tile(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(padding: 10)
    }
}
