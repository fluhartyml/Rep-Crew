//
//  SettingsView.swift
//  Rep Crew
//
//  Your name and profile, the TestFlight invite link, and your crew. Crew member 0 types the link in
//  once; everyone after gets it filled in when they join an invite.
//

import HealthKit
import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \CrewMember.addedAt) private var crew: [CrewMember]

    /// Off by default: the crew sees minutes and calories only when you switch this on (Leaderboard.swift).
    @AppStorage(CrewSettings.shareHealth) private var shareHealth = false
    /// On by default (RC.004): saves sets as strength HKWorkouts and requests Health authorization automatically.
    @AppStorage(CrewSettings.healthSyncEnabled) private var healthSyncEnabled = true
    @State private var healthDeniedNote = false
    @AppStorage(CrewSettings.name) private var name = ""
    @AppStorage(CrewSettings.testFlight) private var testFlight = ""
    @AppStorage(CrewSettings.crewNumber) private var crewNumber = 0
    /// OutsideLinks.Rule (Timeline.swift); set by the first "Leave Rep Crew?" answer.
    @AppStorage(CrewSettings.outsideLinks) private var outsideLinks = OutsideLinks.Rule.ask.rawValue
    /// Checked against iCloud when Settings opens, not left to whenever iCloud answers.
    @State private var isGod = false

    private var linkIsValid: Bool { Invite.isTestFlightLink(testFlight) }

    var body: some View {
        NavigationStack {
            Form {
                // REM: his word 2026-10-24, "it should be obviously displayed at the top" · "yes move it to the top".
                GodModeSection(isOn: isGod)

                Section {
                    TextField("Your first name", text: $name)
                        .font(AppFont.body)
                        .textContentType(.givenName)
                } header: {
                    header("You")
                } footer: {
                    Text("Your crewmates see this name on your invites. You are crew member \(CrewCloud.numberText(crewNumber)).")
                        .font(AppFont.body)
                }

                // Your level, range, flags and title (Access.swift).
                if let me = CrewCloud.shared.myID { MemberAccessSection(memberID: me) }

                MyProfileSection()

                // REM: his word 2026-10-25, body stats "in their profile privately by default" (BodyStats.swift).
                BodyStatsSection()

                Section {
                    if HKHealthStore.isHealthDataAvailable() {
                        Toggle(isOn: $healthSyncEnabled) {
                            Text("Sync Workouts with Apple Health").font(AppFont.bodyBold)
                        }
                        .onChange(of: healthSyncEnabled) { _, isOn in
                            guard isOn else { healthDeniedNote = false; return }
                            Task {
                                let status = await HealthSets.requestAuthorizationIfNeeded()
                                healthDeniedNote = (status == .sharingDenied)
                            }
                        }
                        if healthDeniedNote {
                            Text("Apple Health saving was previously denied. Open Settings → Health → Data Access & Devices → Daily Rep Crew Accountability and turn on Workouts.")
                                .font(AppFont.body).foregroundStyle(.secondary)
                        }
                        // REM: amber 002.2 — the Health permission, on or off, and a way to change it.
                        PermissionAccessRow(kind: .health)
                    }
                    NavigationLink { HealthMatchView() } label: {
                        Text("Match Health Workouts").font(AppFont.bodyBold)
                    }
                    Toggle(isOn: $shareHealth) {
                        Text("Share Minutes and Calories with Your Crewmates").font(AppFont.bodyBold)
                    }
                } header: {
                    header("Health")
                } footer: {
                    Text("Pair workouts other apps saved to Health with your Rep Crew exercises, and pick how they count. Your Health numbers stay on this phone unless you share them; your crewmates always see your reps. Heart rate is never shared.")
                        .font(AppFont.body)
                }

                Section {
                    // REM: amber 002.2 — the Notifications permission, on or off, and a way to change it.
                    PermissionAccessRow(kind: .notifications)
                    NavigationLink { NotificationSettingsView() } label: {
                        Text("Notifications").font(AppFont.bodyBold)
                    }
                } header: {
                    header("Notifications")
                } footer: {
                    Text("Pick which challenges and notices reach this phone.").font(AppFont.body)
                }

                Section {
                    Picker(selection: $outsideLinks) {
                        ForEach(OutsideLinks.Rule.allCases) { Text($0.title).font(AppFont.body).tag($0.rawValue) }
                    } label: {
                        Text("Links Outside Rep Crew").font(AppFont.bodyBold)
                    }
                } header: {
                    header("Leaving the App")
                } footer: {
                    Text("What happens when a video's link would open YouTube outside Rep Crew. Your first answer sets it.")
                        .font(AppFont.body)
                }

                Section {
                    TextField("https://testflight.apple.com/join/…", text: $testFlight, axis: .vertical)
                        .font(AppFont.body)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    header("TestFlight invite link")
                } footer: {
                    Text(linkFooter).font(AppFont.body)
                }

                // REM: His word 2026-10-22: "yes remove it" — Invite to Crew is gone; Share Challenge on
                // each challenge carries the join link.

                Section {
                    if crew.isEmpty {
                        // REM: his wording 2026-10-22 — the old "People whose invites you join" read two ways.
                        Text("No one yet. Your accepted invites show here.").font(AppFont.body)
                    } else {
                        ForEach(crew) { member in
                            HStack {
                                Text(member.name).font(AppFont.bodyBold)
                                Spacer()
                                Text("Crew member \(CrewCloud.numberText(member.crewNumber))").font(AppFont.body)
                            }
                        }
                    }
                } header: {
                    header("Your crewmates")
                }

                BlockedPeopleSection()

                Section {
                    Text(CrewCloud.shared.status).font(AppFont.body)
                    // Set when the app opens (RepCrewApp.container).
                    Text(UserDefaults.standard.bool(forKey: "storeNotInICloud")
                         ? "Your challenges are on this phone only right now. They'll back up to iCloud once it's available."
                         : "Your challenges and reps are set to sync with your iCloud.")
                        .font(AppFont.body).foregroundStyle(.secondary)
                } header: {
                    header("iCloud")
                }
            }
            .navigationTitle("Settings")
            .task {
                await CrewCloud.shared.connect()
                isGod = GodMode.isOn
                await MyProfile.restoreIfNeeded()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.font(AppFont.bodyBold)
                }
            }
            // REM: saved once when Settings closes, not on every keystroke.
            .onDisappear { Task { await MyProfile.saveIfChanged() } }
        }
    }

    private var linkFooter: String {
        if testFlight.isEmpty { return "Invites use Rep Crew's public TestFlight link. Paste a different one here to override it." }
        return linkIsValid ? "Every invite you send includes this link." : "This doesn't look like a TestFlight link. It should start with https://testflight.apple.com/join/"
    }

    private func header(_ text: String) -> some View {
        Text(text).font(AppFont.bodyBold).textCase(nil)
    }
}
