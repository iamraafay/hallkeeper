import HallkeeperCore
import HallkeeperPhone
import SwiftUI

public enum PanelSection: String, CaseIterable, Identifiable {
    case now = "Now", history = "History", settings = "Settings"
    public var id: Self { self }
}

/// Which part of the panel is showing, and the small pictures of running simulators.
@MainActor @Observable final class PanelModel {
    let hall: Hall, phones: Phones
    var section = PanelSection.now
    static let fullSize = CGSize(width: 400, height: 540)
    /// Set by `MenuBar` before the panel opens.
    var size = fullSize
    private(set) var pictures: [String: CGImage] = [:]

    @ObservationIgnored private var screens: [String: ScreenConnection] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(hall: Hall, phones: Phones) { self.hall = hall; self.phones = phones }

    /// Keeps the pictures fresh, only while the panel is open.
    func opened() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshPictures()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
    func closed() {
        task?.cancel(); task = nil
        for screen in screens.values { screen.close() }
        screens = [:]; pictures = [:]
    }

    private func refreshPictures() async {
        let running = section == .now ? hall.rows.filter(\.isRunning).map(\.id) : []
        for id in screens.keys where !running.contains(id) { screens.removeValue(forKey: id)?.close(); pictures[id] = nil }
        for id in running {
            if screens[id] == nil, let screen = try? await hall.host.connect(to: id) {
                guard !Task.isCancelled else { screen.close(); return }
                screens[id] = screen
            }
            if let picture = screens[id].flatMap({ Picture($0)?.image(maxHeight: 120) }) { pictures[id] = picture }
        }
    }
}

struct PanelView: View {
    @Bindable var model: PanelModel
    /// Opens the live window, and starts the simulator first if asked to.
    let openWindow: (String, Bool) -> Void
    let quit: () -> Void
    private var isPairing: Bool { model.section == .settings && model.phones.code != nil }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $model.section) {
                ForEach(PanelSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(12)
            if let text = model.hall.problem ?? model.hall.notice {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(text).font(.callout).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    if model.hall.problem == nil { Button("OK") { model.hall.notice = nil } }
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
            Divider()
            ScrollView {
                switch model.section {
                case .now: NowView(model: model, openWindow: openWindow)
                case .history: HistoryView(hall: model.hall)
                case .settings: SettingsView(hall: model.hall, phones: model.phones, quit: quit)
                }
            }
            .accessibilityHidden(isPairing)
            // Over the list instead of below it, so the whole code is in sight however long the list is.
            .overlay { if isPairing, let code = model.phones.code { PairingView(code: code) { model.phones.cancelCode() } } }
        }
        .frame(width: model.size.width, height: model.size.height)
        // Solid, so the words stay readable whatever is behind the panel.
        .background { Rectangle().fill(.windowBackground).ignoresSafeArea() }
    }
}

/// "● In use · QA, Example · 41 min left". The words carry the meaning; the dot only helps.
struct StatusLine: View {
    let row: Hall.Row
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text([row.status.title, row.detail].compactMap { $0 }.joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var color: Color {
        switch row.status {
        case .free: .green
        case .freeForCI: .teal
        case .yours: .blue
        case .inUse: .orange
        case .outside: .gray
        }
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }
}

struct NowView: View {
    let model: PanelModel
    let openWindow: (String, Bool) -> Void

    var body: some View {
        let hall = model.hall, rows = hall.rows
        VStack(alignment: .leading, spacing: 12) {
            if let text = hall.emptyText(settings: "Settings") { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ForEach(rows) { row in
                HStack(spacing: 10) {
                    Group {
                        if let picture = model.pictures[row.id] {
                            Image(decorative: picture, scale: 1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 5))
                        } else {
                            RoundedRectangle(cornerRadius: 5).fill(.quaternary).frame(width: 25)
                        }
                    }
                    .frame(width: 40, height: 54).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name).fontWeight(.medium)
                        StatusLine(row: row)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if row.status != .free || row.canStart || row.isBusy {
                        Button(title(row)) { openWindow(row.id, row.status == .free) }
                            .disabled(row.isBusy && row.status == .free)
                            .accessibilityLabel("\(title(row)) \(row.name)")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if row.isRunning { openWindow(row.id, false) } }
            }
            ForEach(hall.building) { turn in
                HStack(spacing: 10) {
                    Image(systemName: "hammer").frame(width: 40).foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Building").fontWeight(.medium)
                        Text(hall.describe(turn)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            CrashesView(hall: hall)
            if !hall.state.waiting.isEmpty {
                Divider()
                Heading("Waiting")
                ForEach(Array(hall.state.waiting.enumerated()), id: \.element.id) { index, request in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text([request.agent.title, request.agent.story].compactMap { $0 }.joined(separator: " · "))
                            Text(hall.needs(request)).font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        if index > 0 {
                            Button("Move to Front") { hall.moveToFront(request.id) }.accessibilityLabel("Move \(request.agent.title) to the front")
                        }
                    }
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ row: Hall.Row) -> String {
        switch row.status {
        case .free: "Start"
        case .freeForCI: "View"
        case .yours: "Open"
        case .inUse, .outside: "Watch"
        }
    }
}

/// The latest crashes, one quiet line each. History has all of them.
struct CrashesView: View {
    let hall: Hall
    private static let most = 3

    var body: some View {
        let crashes = hall.recentCrashes
        if !crashes.isEmpty {
            Divider()
            HStack {
                Heading("Crashes")
                Button("Clear") { hall.clearCrashes() }.controlSize(.small).accessibilityLabel("Clear crashes")
            }
            ForEach(crashes.prefix(Self.most)) { crash in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(crash.time.formatted(date: .omitted, time: .shortened)).font(.callout.monospacedDigit())
                    Text(crash.text + (crash.times > 1 ? " \(crash.times) times at the same place." : "")).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.secondary).accessibilityElement(children: .combine)
            }
            if crashes.count > Self.most { Text("\(crashes.count - Self.most) more in History").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct HistoryView: View {
    let hall: Hall
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if hall.record.isEmpty { Text("Nothing has happened yet.").foregroundStyle(.secondary) }
            ForEach(days, id: \.day) { day in
                Heading(day.day.formatted(date: .abbreviated, time: .omitted))
                ForEach(day.events) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(event.time.formatted(date: .omitted, time: .shortened)).font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary).frame(width: 66, alignment: .trailing)
                        Text(event.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var days: [(day: Date, events: [Event])] {
        var days: [(day: Date, events: [Event])] = []
        for event in hall.record.reversed() {
            let day = Calendar.current.startOfDay(for: event.time)
            if days.last?.day == day { days[days.count - 1].events.append(event) } else { days.append((day, [event])) }
        }
        return days
    }
}

struct SettingsView: View {
    let hall: Hall
    let phones: Phones
    let quit: () -> Void
    @State private var problem: String?
    /// Why the switch for crash pop-ups didn't move.
    @State private var popupProblem: String?
    /// The simulator a new project name is being typed for.
    @State private var naming: String?
    @State private var project = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem {
                HStack(alignment: .firstTextBaseline) {
                    Text(problem).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    Button("OK") { self.problem = nil }
                }
                .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            Heading("Simulators")
            if hall.state.list.isEmpty { Text("None yet. Add one below.").foregroundStyle(.secondary) }
            ForEach(hall.state.list) { listed(simulator: $0) }
            // While something is wrong, the line at the top says what. Nothing could be added then.
            if hall.problem == nil {
                Divider()
                Heading("Also on this Mac")
                if hall.notOnList.isEmpty { Text(hall.noOthersText).foregroundStyle(.secondary) }
                ForEach(hall.notOnList) { simulator in
                    HStack {
                        label(simulator.name, simulator.system)
                        Button("Add") { attempt { try hall.add(simulator.id) } }.accessibilityLabel("Add \(simulator.name), \(simulator.system)")
                    }
                }
            }
            Divider()
            Heading("Time for an agent’s turn")
            ForEach([Role.ci, .builder, .qa, .product], id: \.self) { role in
                let minutes = hall.minutes(for: role)
                HStack {
                    Text(role.title).frame(maxWidth: .infinity, alignment: .leading)
                    Stepper {
                        Text("\(minutes) minutes").monospacedDigit()
                    } onIncrement: { hall.setMinutes(minutes + 5, for: role) } onDecrement: { hall.setMinutes(minutes - 5, for: role) }
                    .accessibilityLabel("\(role.title), \(minutes) minutes")
                }
            }
            Text("A change also counts for turns that are running.").font(.caption).foregroundStyle(.secondary)
            Divider()
            PhonesView(phones: phones, clock: hall.clock)
            Divider()
            Heading("Crashes")
            Toggle(isOn: Binding { hall.hidesPopups } set: { hidden in
                Task { do { try await hall.setPopups(hidden: hidden); popupProblem = nil } catch { popupProblem = "Crash pop-ups are still \(hall.hidesPopups ? "off" : "on"). \(error.localizedDescription) You can try again." } }
            }) {
                Text("Turn off crash pop-ups for every app on this Mac").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .disabled(hall.isChangingPopups)
            if let popupProblem { Text(popupProblem).fixedSize(horizontal: false, vertical: true) }
            Text("macOS has one setting for all apps, not only simulators. While this is on and Hallkeeper is open, no app’s crash opens a window. Hallkeeper shows a line under Now instead. Turning this off, or quitting Hallkeeper, puts macOS’s setting back as it was.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text(version).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit Hallkeeper", action: quit)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func listed(simulator: ListedSimulator) -> some View {
        let busy = hall.whyBusy(simulator.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                label(simulator.name, hall.simulator(simulator.id)?.system ?? Hall.missingText)
                Menu(simulator.ciProject.map { "CI for \($0)" } ?? "Any agent") {
                    Button("Any agent") { attempt { try hall.keep(simulator.id, forCIOf: nil) } }
                    ForEach(hall.projects, id: \.self) { name in
                        Button("CI for \(name)") { attempt { try hall.keep(simulator.id, forCIOf: name) } }
                    }
                    Button("CI for another project…") { project = ""; naming = simulator.id }
                }
                .fixedSize().disabled(busy != nil).accessibilityLabel("Who \(simulator.name) is for: \(simulator.ciProject.map { "CI for \($0)" } ?? "any agent")")
                Button("Remove") { attempt { try hall.remove(simulator.id) } }.disabled(busy != nil).accessibilityLabel("Remove \(simulator.name)")
            }
            if let busy { Text("Can’t be changed now: \(busy).").font(.caption).foregroundStyle(.secondary) }
            if naming == simulator.id && busy == nil {
                HStack {
                    TextField("Project name", text: $project).onSubmit { saveProject(simulator.id) }
                    Button("Save") { saveProject(simulator.id) }
                    Button("Cancel") { naming = nil }
                }
            }
        }
    }

    private func label(_ name: String, _ system: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
            Text(system).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    private func saveProject(_ id: String) { if attempt({ try hall.keep(id, forCIOf: project) }) { naming = nil } }
    @discardableResult private func attempt(_ work: () throws -> Void) -> Bool {
        do { try work(); problem = nil; return true } catch { problem = error.localizedDescription; return false }
    }
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "Version \(info["CFBundleShortVersionString"] as? String ?? "0") (\(info["HallkeeperCommit"] as? String ?? "development"))"
    }
}
