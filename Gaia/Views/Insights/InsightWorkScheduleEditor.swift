import GaiaSDK
import SwiftUI

struct InsightWorkScheduleEditor: View {
    struct Snapshot: Identifiable {
        let id = UUID()
        let initial: [InsightWorkday]
        let revision: Int
        let zone: String
        let canEditZone: Bool
    }

    @Environment(\.dismiss) private var dismiss
    @State private var week: [InsightWorkday]
    @State private var selected: Set<Int>
    @State private var zone: String
    private let snapshot: Snapshot
    private let save: ([InsightWorkday], String?) -> Void

    init(snapshot: Snapshot, save: @escaping ([InsightWorkday], String?) -> Void) {
        _zone = State(initialValue: snapshot.zone)
        self.snapshot = snapshot
        self.save = save
        _selected = State(initialValue: Set(snapshot.initial.map(\.day)))
        _week = State(initialValue: (1...7).map { day in
            snapshot.initial.first { $0.day == day } ?? InsightWorkday(day: day)
        })
    }

    private var schedule: [InsightWorkday] { week.filter { selected.contains($0.day) } }
    private var changed: Bool { schedule != snapshot.initial || zone != snapshot.zone }
    private var problem: String? {
        switch InsightWorkday.problem(in: schedule) {
        case .invalidDays: "Choose at least one workday."
        case .invalidTime(let day): "Choose different start and end times for \(name(day))."
        case let .overlapping(day, next): "\(name(day)) overlaps \(name(next)). Shorten one of the intervals."
        case nil: nil
        }
    }

    private func name(_ day: Int) -> String { Calendar.current.weekdaySymbols[day % 7] }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if snapshot.canEditZone {
                        InsightTimeZoneField(selection: $zone)
                    } else {
                        Label(snapshot.zone, systemImage: "globe")
                        Text("Change the time zone under Sources and delivery → Schedule and quiet hours.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("insights.hours.error")
                    }
                    ForEach($week) { $entry in
                        dayRow($entry)
                    }
                } header: {
                    Text("Workdays")
                } footer: {
                    Text("GAIA plans around these hours in every inbox. A finish time before the start continues into the next day.")
                }
                Section {
                    if selected.count > 1 {
                        Menu {
                            ForEach(schedule) { source in
                                Button("Use \(name(source.day)) hours") {
                                    for index in week.indices where selected.contains(week[index].day) {
                                        week[index].start = source.start
                                        week[index].end = source.end
                                    }
                                }
                            }
                        } label: {
                            Label("Copy hours to all workdays", systemImage: "doc.on.doc")
                        }
                    }
                    Button("Restore weekday defaults", systemImage: "arrow.counterclockwise") {
                        week = InsightWorkday.standardWeek + [.init(day: 6), .init(day: 7)]
                        selected = Set(1...5)
                    }
                    .disabled(schedule == InsightWorkday.standardWeek)
                    .accessibilityIdentifier("insights.hours.reset")
                }
            }
            .gaiaReadableListContent()
            .privacySensitive()
            .navigationTitle("Working hours")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(changed)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(schedule, zone == snapshot.zone ? nil : zone) }
                        .disabled(!changed || problem != nil || InsightTimeZone.resolve(zone) == nil)
                        .accessibilityIdentifier("insights.hours.save")
                }
            }
        }
    }

    private func dayRow(_ entry: Binding<InsightWorkday>) -> some View {
        let value = entry.wrappedValue
        let enabled = selected.contains(value.day)
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(name(value.day), isOn: Binding(get: { enabled }, set: { on in
                if on { selected.insert(value.day) } else { selected.remove(value.day) }
            }))
            .accessibilityIdentifier("insights.hours.day.\(value.day)")
            if enabled {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        time("Start", day: value.day, value: entry.start)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("until")
                        time("Finish", day: value.day, value: entry.end)
                    }
                    VStack(alignment: .leading) {
                        InsightClock.picker("Start", value: entry.start)
                        InsightClock.picker("Finish", value: entry.end)
                    }
                }
                if value.end < value.start {
                    Label("Finishes on \(name(value.day % 7 + 1))", systemImage: "moon")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func time(_ title: String, day: Int, value: Binding<String>) -> some View {
        InsightClock.picker(title, value: value)
            .labelsHidden()
            .accessibilityLabel("\(name(day)) \(title)")
            .accessibilityIdentifier("insights.hours.\(title.lowercased()).\(day)")
    }
}
