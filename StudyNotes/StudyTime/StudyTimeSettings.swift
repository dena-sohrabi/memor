import SwiftUI

/// The timeout (how long a break can be before it stops counting), the
/// daily goal, what counts, and where the widgets are. In Settings, and
/// behind the gear on the Study Time screen.
struct StudyTimeSettingsPage: View {
    @AppStorage(StudyClock.timeoutKey) private var timeout = StudyClock.defaultTimeout
    @AppStorage(StudyClock.goalKey) private var goal = StudyClock.defaultGoal

    var body: some View {
        Form {
            Section {
                Picker("Stop Counting After", selection: $timeout) {
                    ForEach(StudyClock.timeouts, id: \.self) { Text("\($0) min").tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                TimeoutExample(timeout: timeout)
            } header: {
                Text("Stop Counting After")
            } footer: {
                Text("When you stop for longer than this, the time stops counting at the last thing you did, and starts again when you're back. Changing it counts past days again too.")
            }

            Section {
                Picker(selection: $goal) {
                    ForEach(StudyClock.goals, id: \.self) { Text(StudyTimeFormat.duration($0)).tag($0) }
                } label: {
                    SettingsLabel("Daily Goal", systemImage: "target", color: .orange)
                }
            } footer: {
                Text("A day's square in the grid turns fully green once you reach it.")
            }

            Section {
                countsRow("Writing and drawing with Apple Pencil", systemImage: "pencil.tip", color: .blue)
                countsRow("Typing notes", systemImage: "keyboard.fill", color: .gray)
                countsRow("Reading, scrolling and turning pages", systemImage: "book.pages.fill", color: .brown)
                countsRow("Highlighting", systemImage: "highlighter", color: .yellow)
                countsRow("Talking with your study pal, and calls", systemImage: "bubble.left.and.bubble.right.fill", color: .orange)
            } header: {
                Text("What Counts")
            } footer: {
                Text("Anything you do while a notebook or PDF is open, and talking with your study pal anywhere. Looking around the library doesn't count. Your study time is kept in your iCloud with your notes, so it adds up across your iPads.")
            }

            Section {
                widgetRow("Today", detail: "Today's time, your goal and streak. Also on the Lock Screen.", systemImage: "square.fill")
                widgetRow("This Week", detail: "A bar for each of the last seven days.", systemImage: "rectangle.fill")
                widgetRow("Study Grid", detail: "Your days as squares, like the grid here.", systemImage: "square.grid.3x3.fill")
            } header: {
                Text("Widgets")
            } footer: {
                Text("To add one, touch and hold the Home Screen or Lock Screen, tap Edit, then Add Widget, and choose Memor.")
            }
        }
        .navigationTitle("Study Time")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func countsRow(_ title: String, systemImage: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(systemImage: systemImage, color: color)
        }
    }

    private func widgetRow(_ title: String, detail: String, systemImage: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            SettingsIcon(systemImage: systemImage, color: .green)
        }
    }
}

/// An hour of made-up study, a dot for each thing done, to show how the
/// timeout changes what counts.
private struct TimeoutExample: View {
    let timeout: Int

    /// Minutes into the hour.
    private static let moments: [Double] = [0, 1, 3, 4, 6, 9, 10, 13, 24, 25, 27, 29, 31, 40, 41, 43, 44, 51, 52, 54, 58, 59]

    private var counted: [(from: Double, to: Double)] {
        zip(Self.moments, Self.moments.dropFirst())
            .filter { $1 - $0 <= Double(timeout) }
            .map { (from: $0, to: $1) }
    }

    var body: some View {
        let minutes = Int(counted.reduce(0) { $0 + $1.to - $1.from })
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7)
                context.fill(track, with: .color(.primary.opacity(0.07)))
                for span in counted {
                    let rect = CGRect(x: size.width * span.from / 60, y: 0, width: size.width * (span.to - span.from) / 60, height: size.height)
                    context.fill(Path(rect), with: .color(.green.opacity(0.55)))
                }
                for moment in Self.moments {
                    let x = min(max(size.width * moment / 60, 4), size.width - 4)
                    context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: size.height / 2 - 3.5, width: 7, height: 7)), with: .color(.primary))
                }
            }
            .frame(height: 28)
            .clipShape(.rect(cornerRadius: 7))
            .animation(.snappy, value: timeout)
            HStack {
                ForEach(["0", "15", "30", "45", "60 min"], id: \.self) { label in
                    Text(label)
                    if label != "60 min" { Spacer() }
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Text("With \(timeout) min, this hour of study counts as **\(minutes) min**.")
                .font(.subheadline)
                .contentTransition(.numericText())
                .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example: with a \(timeout) minute timeout, an hour of study with breaks counts as \(minutes) minutes.")
    }
}
