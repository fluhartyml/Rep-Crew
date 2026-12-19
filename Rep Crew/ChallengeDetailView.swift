//
//  ChallengeDetailView.swift
//  Rep Crew
//
//  Today's goals with what's left, quick buttons to log reps, and a day-by-day record.
//

import SwiftUI
import SwiftData

struct ChallengeDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let challenge: Challenge

    @State private var customGoal: ExerciseGoal?
    @State private var setGoal: ExerciseGoal?
    @State private var confirmingDelete = false
    @State private var confirmingClose = false
    @State private var runningRoutine = false
    @State private var editingExercises = false
    @State private var promptingNameFor: PendingInviteAction?
    @State private var showShareSheet = false
    @State private var refreshTick = 0

    private enum PendingInviteAction: Identifiable {
        case shareSheet, contactInvite
        var id: Int { self == .shareSheet ? 0 : 1 }
    }
    @State private var closeFailed: String?
    /// Read so this screen redraws the moment a closing arrives (ChallengeClose.swift).
    @AppStorage(CrewSettings.closedChallenges) private var closedChallenges = ""
    /// The leader removed you; your own reps stay, the crew parts go.
    @State private var removed = false
    /// True when this member may close the challenge (CrewCloud.mayClose), read once the levels load.
    @State private var mayClose = false
    /// People asking to join, when you lead this challenge.
    @State private var joinRequests: [JoinRequest] = []

    @AppStorage(CrewSettings.name) private var name = ""
    @AppStorage(CrewSettings.testFlight) private var testFlight = ""
    @AppStorage(CrewSettings.crewNumber) private var crewNumber = 0

    var body: some View {
        List {
            Section { summary }

            if let notice = closingNotice {
                Section {
                    Label(notice, systemImage: "lock.fill").font(AppFont.bodyBold)
                }
            }

            if challenge.isActive {
                Section {
                    // Every exercise in order, one timed set at a time (Routine.swift).
                    if challenge.allGoals.count > 1 {
                        Button { runningRoutine = true } label: {
                            Label("Start Routine", systemImage: "list.bullet.clipboard").font(AppFont.bodyBold)
                        }
                    }
                    ForEach(challenge.sortedGoals) { goal in
                        GoalRow(goal: goal, onCustom: { customGoal = goal }, onStartSet: { setGoal = goal })
                    }
                } header: {
                    Text("Today").font(AppFont.bodyBold).textCase(nil)
                }
            }

            if !challenge.isFinished {
                Section {
                    // Pair workouts other apps saved to Health with these exercises (HealthMatch.swift).
                    NavigationLink { HealthMatchView() } label: {
                        Label("Match Health Workouts", systemImage: "heart.text.square").font(AppFont.bodyBold)
                    }
                }
                // Every day, or only the weekdays you pick (MyWeek.swift).
                MyWeekSection(challenge: challenge)
            }

            if removed {
                Section {
                    Text("The leader removed you from this challenge. Your own reps are still here.").font(AppFont.body)
                }
            } else {
                JoinRequestsSection(challenge: challenge, requests: $joinRequests)

                LeaderboardSection(challenge: challenge)

                PhotoBoardSection(crewID: challenge.crewID, leaderID: challenge.leaderID, canAdd: true)
            }

            ActivitySection(challenge: challenge)

            Section {
                ForEach(challenge.allDays, id: \.self) { day in
                    // Each set that day, with its time and heart rate (DailyStats.swift).
                    if day <= Calendar.current.startOfDay(for: .now) {
                        NavigationLink { DaySetsView(challenge: challenge, day: day) } label: { DayRow(challenge: challenge, day: day) }
                    } else {
                        DayRow(challenge: challenge, day: day)
                    }
                }
            } header: {
                Text("Every day").font(AppFont.bodyBold).textCase(nil)
            }

            if !removed { CrewMessagesSection(challenge: challenge) }

            Section {
                if !challenge.crewID.isEmpty {
                    HStack {
                        Text("Join Code").font(AppFont.body)
                        Spacer()
                        Text(Invite.joinCode(for: challenge.crewID))
                            .font(AppFont.bodyBold)
                            .monospaced()
                            .textSelection(.enabled)
                    }
                }
                // RC.001 & RC.002: Prompt once for display name if blank before sharing; ensure published so join code works.
                if name.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        promptingNameFor = .shareSheet
                    } label: {
                        Label("Share Challenge", systemImage: "square.and.arrow.up").font(AppFont.bodyBold)
                    }
                    Button {
                        promptingNameFor = .contactInvite
                    } label: {
                        Label("Invite a Contact", systemImage: "person.crop.circle.badge.plus").font(AppFont.bodyBold)
                    }
                } else {
                    ShareLink(item: shareText) {
                        Label("Share Challenge", systemImage: "square.and.arrow.up").font(AppFont.bodyBold)
                    }
                    .simultaneousGesture(TapGesture().onEnded { publishForJoinCode() })
                    Button {
                        publishForJoinCode()
                        ContactsPresenter.shared.invite(text: shareText)
                    } label: {
                        Label("Invite a Contact", systemImage: "person.crop.circle.badge.plus").font(AppFont.bodyBold)
                    }
                }
                if challenge.leaderID.isEmpty && !challenge.isFinished {
                    Button { editingExercises = true } label: {
                        Label("Edit Exercises", systemImage: "slider.horizontal.3").font(AppFont.bodyBold)
                    }
                }
                if canClose {
                    Button(role: .destructive) { confirmingClose = true } label: {
                        Label("Archive Challenge", systemImage: "archivebox.fill").font(AppFont.bodyBold)
                    }
                }
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Delete Challenge", systemImage: "trash").font(AppFont.bodyBold)
                }
            } header: {
                Text("Challenge Actions").font(AppFont.bodyBold).textCase(nil)
            }
        }
        .navigationTitle(challenge.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            refreshTick &+= 1
            CrewCloud.shared.syncRevision &+= 1
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshTick &+= 1
                CrewCloud.shared.syncRevision &+= 1
            }
        }
        .crewNavGlyphs()
        .sheet(item: $customGoal) { goal in CustomRepsView(goal: goal) }
        .sheet(item: $setGoal) { goal in SetTimerView(goal: goal) }
        .sheet(isPresented: $runningRoutine) { RoutineView(challenge: challenge) }
        .sheet(isPresented: $editingExercises) { EditExercisesView(challenge: challenge) }
        .sheet(item: $promptingNameFor) { action in
            PromptNameBeforeInviteSheet {
                publishForJoinCode()
                switch action {
                case .shareSheet: showShareSheet = true
                case .contactInvite: ContactsPresenter.shared.invite(text: shareText)
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            ActivityShareSheet(text: shareText)
        }
        .onAppear { assignCrewID() }
        // Only once something is paired, so opening a challenge never asks for Health access by itself.
        .task { if challenge.countsHealth { await HealthLibrary.shared.refresh() } else { await DailyStats.refreshHealthIfAllowed() } }
        .task(id: challenge.crewID) { joinRequests = await JoinRequestsSection.load(challenge) }
        .task(id: challenge.crewID) { mayClose = await CrewCloud.shared.mayClose(leaderID: challenge.leaderID) }
        .task(id: challenge.crewID) {
            guard !challenge.leaderID.isEmpty, let me = CrewCloud.shared.myID else { return }
            removed = await CrewCloud.shared.banned(crewID: challenge.crewID, leaderID: challenge.leaderID).contains(me)
        }
        .confirmationDialog("Delete \(challenge.title)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Challenge and All Its Reps", role: .destructive) {
                context.delete(challenge)
                try? context.save()
                dismiss()
            }
        } message: {
            Text("This can't be undone.")
        }
        .confirmationDialog("Archive \(challenge.title)?", isPresented: $confirmingClose, titleVisibility: .visible) {
            // REM: his TestFlight note 10-30 07:12, "Archive challenge change the wording of this prompt", and his
            // "yes build it" 2026-10-31 to: Archive …? / Start Again from it / Archive for Everyone. It isn't
            // final (his word: "you just make a new one from the closed one"), so "can't be undone" is gone.
            Button("Archive for Everyone", role: .destructive) { Task { await close() } }
        } message: {
            Text("It ends today for the whole crew and moves to Finished. Everyone's reps stay, and you can Start Again from it anytime.")
        }
        .alert("Couldn't archive the challenge", isPresented: Binding(get: { closeFailed != nil }, set: { if !$0 { closeFailed = nil } })) {
            Button("OK") { closeFailed = nil }
        } message: {
            Text(closeFailed ?? "")
        }
    }

    private var closingNotice: String? { _ = closedChallenges; return ChallengeClosure.notice(challenge.crewID) }

    /// His rule: the crew leader closes their own challenge; a coach can close anyone's; and (2026-10-31)
    /// anyone whose level is at least the leader's.
    private var canClose: Bool {
        guard !challenge.crewID.isEmpty, !challenge.isFinished else { return false }
        return mayClose
    }

    private func close() async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let ok = await CrewCloud.shared.close(crewID: challenge.crewID, leaderID: challenge.leaderID,
                                              senderName: trimmed.isEmpty ? "A crew member" : trimmed)
        if ok {
            closedChallenges = UserDefaults.standard.string(forKey: CrewSettings.closedChallenges) ?? ""
        } else {
            closeFailed = CrewCloud.shared.status.hasPrefix("Couldn't archive") ? CrewCloud.shared.status : "Check that you're signed in to iCloud, then try again."
        }
    }

    /// This challenge as an invite. His word: Share Challenge is one button that always works,
    /// so the join link uses the built-in TestFlight link and "A crew member" when Settings is blank.
    private var challengeInvite: Invite? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !challenge.crewID.isEmpty else { return nil }
        return Invite(from: trimmed.isEmpty ? "A crew member" : trimmed, crewNumber: crewNumber, testFlight: Invite.testFlightLink(testFlight),
                      challenge: Invite.ChallengeInfo(challenge), fromID: CrewCloud.shared.myID)
    }

    /// Every copy of a shared challenge carries the same crew ID, so joining twice doesn't duplicate it.
    private func assignCrewID() {
        if challenge.crewID.isEmpty { challenge.crewID = UUID().uuidString }
    }

    /// Ensures the challenge exists in CloudKit so recipients can join immediately with the short join code (RC.001).
    private func publishForJoinCode() {
        assignCrewID()
        let info = Invite.ChallengeInfo(challenge)
        let leader = name.trimmingCharacters(in: .whitespaces)
        let num = crewNumber
        let link = Invite.testFlightLink(testFlight)
        let isPublic = challenge.isPublic
        Task {
            await CrewCloud.shared.ensurePublished(info, leaderName: leader.isEmpty ? "Crew Leader" : leader,
                                                   leaderNumber: num, testFlight: link, isPublic: isPublic)
        }
    }

    /// Today's results, then the join link when there is one.
    private var shareText: String {
        guard let invite = challengeInvite else { return crewReport }
        return crewReport + "\n\n" + invite.message(isPublic: challenge.isPublic)
    }

    /// Today's results as plain text, ready for a group message.
    private var crewReport: String {
        var lines = [challenge.title]
        if let day = challenge.dayNumber() {
            lines[0] += " — Day \(day) of \(challenge.days)"
            for goal in challenge.sortedGoals {
                let done = goal.total(on: .now)
                let mark = done >= goal.dailyTarget ? " ✅" : ""
                lines.append("\(goal.name): \(goal.unit.amount(done))/\(goal.unit.label(goal.dailyTarget))\(mark)")
            }
        }
        lines.append("\(challenge.completedDays) of \(challenge.days) days completed")
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            if challenge.isClosed {
                Text("Archived").font(AppFont.title)
            } else if let day = challenge.dayNumber() {
                Text("Day \(day) of \(challenge.days)").font(AppFont.title)
                if challenge.isComplete(on: .now) {
                    Label("Today's challenge complete", systemImage: "checkmark.seal.fill")
                        .font(AppFont.bodyBold)
                        .foregroundStyle(.green)
                }
                if let stats = challenge.statsText(on: .now) {
                    Text("Today: \(stats)").font(AppFont.bodyBold)
                }
            } else if !challenge.hasStarted {
                Text("Starts \(challenge.startDate.formatted(date: .complete, time: .omitted))").font(AppFont.heading)
            } else {
                Text("Finished").font(AppFont.title)
            }
            Text("\(challenge.completedDays) of \(challenge.days) days completed").font(AppFont.body)
        }
        .padding(.vertical, 6)
    }
}

private struct GoalRow: View {
    @Environment(\.modelContext) private var context
    let goal: ExerciseGoal
    let onCustom: () -> Void
    let onStartSet: () -> Void
    @State private var loggingFood = false

    var body: some View {
        let done = goal.total(on: .now)
        let left = goal.remaining(on: .now)
        let byHealth = left > 0 && goal.checkedByHealth(on: .now)
        let minutes = goal.healthMinutes(on: .now)
        let calories = goal.healthCalories(on: .now)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(goal.name).font(AppFont.heading)
                Spacer()
                Text("\(goal.unit.amount(done)) / \(goal.unit.amount(goal.dailyTarget))").font(AppFont.bigNumber).monospacedDigit()
            }
            ProgressView(value: Double(min(done, goal.dailyTarget)), total: Double(goal.dailyTarget))
                .tint(left == 0 ? .green : .accentColor)
            // Undo sits on the "to go" line so the add buttons get the full width.
            HStack {
                Text(left == 0 ? "Goal met" : (byHealth ? "Checked off by a Health workout" : "\(goal.unit.label(left)) to go"))
                    .font(AppFont.bodyBold)
                    .foregroundStyle(left == 0 || byHealth ? .green : .primary)
                Spacer()
                Button { undo() } label: {
                    Image(systemName: "arrow.uturn.backward").font(AppFont.bodyBold)
                }
                .buttonStyle(.bordered)
                .disabled(goal.lastEntry(on: .now) == nil)
                .accessibilityLabel("Undo last entry")
            }
            if minutes > 0 || calories > 0 {
                Text("From Health today: " + [minutes > 0 ? "\(minutes) min" : nil, calories > 0 ? "\(calories) cal" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
            }
            if goal.unit.logsFood {
                // REM: Smitty's "I didn't eat…" (his word 2026-11-01): one button opens the box; today's list below it.
                Button { loggingFood = true } label: {
                    Label("I Didn't Eat…", systemImage: "fork.knife").font(AppFont.bodyBold)
                }
                .buttonStyle(.borderedProminent)
                FoodTodayList(goal: goal)
            } else {
            // +5, +10, Other, then the whole daily goal in one tap (Michael's layout).
            HStack(spacing: 10) {
                ForEach(goal.unit.quickAdds, id: \.self) { amount in
                    addButton(amount)
                }
                Button("Other") { onCustom() }
                    .font(AppFont.bodyBold)
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .fixedSize()
                // REM: a skips goal is usually 1, the same as its +1 button; don't show it twice.
                addButton(goal.dailyTarget)
                Spacer(minLength: 0)
            }
            }
            if goal.unit == .ounces { WaterFromHealthButton(goal: goal) }
            // Times a set and saves it to Health as a workout (SetTimer.swift). Not for skips: nothing to time.
            if goal.unit.isTimed {
                Button { onStartSet() } label: {
                    Label("Start Set", systemImage: "timer").font(AppFont.bodyBold)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 8)
        .sheet(isPresented: $loggingFood) {
            FoodLogSheet(unit: goal.unit) { count, food in goal.logFood(count: count, food: food, in: context) }
        }
    }

    private func addButton(_ amount: Int) -> some View {
        Button("+\(goal.unit.amount(amount))") { log(amount) }
            .font(AppFont.bodyBold)
            .buttonStyle(.bordered)
            .lineLimit(1)
            .fixedSize()
    }

    private func log(_ count: Int) {
        let entry = RepEntry(count: count)
        entry.goal = goal
        context.insert(entry)
        try? context.save()
        if goal.unit.isTimed {
            HealthSets.saveQuickSetIfEnabled(exercise: goal.name, reps: count)
        }
    }

    private func undo() {
        if let last = goal.lastEntry(on: .now) { context.delete(last); try? context.save() }
    }
}

private struct DayRow: View {
    let challenge: Challenge
    let day: Date

    var body: some View {
        let isToday = Calendar.current.isDateInToday(day)
        let isFuture = day > Calendar.current.startOfDay(for: .now)
        let complete = challenge.isComplete(on: day)
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(isToday ? "Today" : day.formatted(.dateTime.weekday(.wide).month().day()))
                    .font(AppFont.bodyBold)
                if !isFuture {
                    Text(challenge.sortedGoals.map { "\($0.name) \($0.unit.amount($0.total(on: day)))" }.joined(separator: " · "))
                        .font(AppFont.body)
                    if let stats = challenge.statsText(on: day) {
                        Text(stats).font(AppFont.body).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Image(systemName: complete ? "checkmark.circle.fill" : (isFuture || isToday ? "circle" : "xmark.circle"))
                .font(AppFont.heading)
                .foregroundStyle(complete ? .green : (isFuture || isToday ? .secondary : .red))
                .accessibilityLabel(complete ? "Completed" : (isFuture ? "Coming up" : (isToday ? "In progress" : "Missed")))
        }
        .padding(.vertical, 2)
    }
}

private struct CustomRepsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let goal: ExerciseGoal

    @State private var text = ""
    @FocusState private var focused: Bool

    private var count: Int { goal.unit.count(from: text) ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(goal.unit.title, text: $text)
                        .keyboardType(goal.unit.takesDecimal ? .decimalPad : .numberPad)
                        .font(AppFont.bigNumber)
                        .focused($focused)
                } header: {
                    Text(goal.unit == .reps ? "How many \(goal.name.lowercased())?" : "How many \(goal.unit.rawValue) of \(goal.name.lowercased())?").font(AppFont.bodyBold).textCase(nil)
                } footer: {
                    Text("\(goal.unit.label(goal.remaining(on: .now))) to go today.").font(AppFont.body)
                }
            }
            .navigationTitle("Log \(goal.unit.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.font(AppFont.body)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        let entry = RepEntry(count: count)
                        entry.goal = goal
                        context.insert(entry)
                        try? context.save()
                        if goal.unit.isTimed {
                            HealthSets.saveQuickSetIfEnabled(exercise: goal.name, reps: count)
                        }
                        dismiss()
                    }
                    .font(AppFont.bodyBold)
                    .disabled(count <= 0)
                }
            }
            .onAppear {
                text = goal.unit.amount(max(goal.remaining(on: .now), goal.unit.scale)).replacingOccurrences(of: ",", with: "")
                focused = true
            }
        }
        .presentationDetents([.medium])
    }
}


/// One-time prompt before sending an invite when an existing account still has a blank display name (RC.002).
private struct PromptNameBeforeInviteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CrewSettings.name) private var name = ""
    @State private var typed = ""
    @FocusState private var focused: Bool
    let onSaved: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your display name", text: $typed)
                        .font(AppFont.heading)
                        .textContentType(.name)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                } header: {
                    Text("Add Your Name").font(AppFont.bodyBold).textCase(nil)
                } footer: {
                    Text("So your crewmates see your real name on this invite instead of Anonymous. You can change it anytime in Profile.")
                        .font(AppFont.body)
                }
            }
            .navigationTitle("Before You Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.font(AppFont.body)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { save() }
                        .font(AppFont.bodyBold)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        name = trimmed
        Task { await MyProfile.saveIfChanged() }
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onSaved() }
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
