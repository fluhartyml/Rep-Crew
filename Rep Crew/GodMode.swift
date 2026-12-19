//
//  GodMode.swift
//  Rep Crew
//
//  His word, 2026-10-22: "i plan on having 'god mode'" · "my apple id gets god permissions" ·
//  on screen it's "Coach Mode" · "a crew leader … gets moderator permissions for their only
//  challenges. my coach mode is for any challenge and i should be able to grant and ungrant
//  coach permissions to worthy individuals".
//
//  Three levels:
//    Leader  — whoever created a challenge; moderates that challenge only.
//    Coach   — moderates every challenge (Reports, remove photos and messages, ban). He makes
//              someone a coach by writing a CoachGrant (name = coach.<their ID>); deleting it
//              takes it back.
//    Owner   — him (GodMode.ids): a coach who can also grant and revoke coaches.
//
//  Every check uses the iCloud ID CloudKit stamps on a record as its creator — never a field
//  the writer filled in, which anyone could fake.
//

import CloudKit
import SwiftUI

enum GodMode {
    /// His iCloud user IDs for this container. Development ID read off his 16e 2026-10-22 22:3x
    /// (build 43). Production not yet confirmed to match; if Coach Mode is missing on a
    /// TestFlight build, read it there and add it here.
    static let ids: Set<String> = ["_9c345d5e0487de171f04792dc4b88366"]

    /// True when this phone is a coach (or him).
    /// REM: while he is viewing the app as another level (View Home As), he is a coach only if that
    /// level is 250+. Pretending only ever takes powers away, so nothing can be gained by it.
    @MainActor static var isOn: Bool {
        guard let me = CrewCloud.shared.myID else { return false }
        if ids.contains(me), let level = CrewCloud.shared.viewAsLevel { return level >= MemberAccessSection.coachLevel }
        return ids.contains(me) || CrewCloud.shared.coaches[me] != nil
    }

    /// True when this phone is him: the only one who grants and revokes coaches. False while he views as another level.
    @MainActor static var isOwner: Bool { isRealOwner && CrewCloud.shared.viewAsLevel == nil }

    /// True when this phone is him, even while viewing as another level. Only View Home As uses it.
    @MainActor static var isRealOwner: Bool { CrewCloud.shared.myID.map(ids.contains) ?? false }
}

extension CrewCloud {
    /// Who wrote a record, as CloudKit recorded it. On the writer's own phone CloudKit says
    /// "__defaultOwner__" instead of the ID, so that maps back to this phone's ID.
    func writer(of record: CKRecord) -> String? {
        guard let name = record.creatorUserRecordID?.recordName else { return nil }
        return name == CKCurrentUserDefaultName ? myID : name
    }

    /// A removal or ban counts when the challenge's leader, a coach, or he wrote it.
    func isModerator(_ id: String?, leaderID: String?) -> Bool {
        guard let id else { return false }
        return id == leaderID || GodMode.ids.contains(id) || coaches[id] != nil
    }

    /// Coaches are the CoachGrants he wrote. Grants written by anyone else don't count.
    func loadCoaches() async {
        let query = CKQuery(recordType: "CoachGrant", predicate: NSPredicate(value: true))
        guard let (results, _) = try? await db.records(matching: query, resultsLimit: 200) else { return }
        var found: [String: String] = [:]
        for record in results.compactMap({ try? $0.1.get() }) {
            guard let by = writer(of: record), GodMode.ids.contains(by),
                  let id = record["coachID"] as? String else { continue }
            found[id] = record["name"] as? String ?? "Coach"
        }
        coaches = found
    }

    /// Owner only: make someone a coach, or take it back.
    func setCoach(_ id: String, name: String, on: Bool) async -> Bool {
        await connect()
        guard GodMode.isOwner else { return false }
        let recordID = CKRecord.ID(recordName: "coach.\(id)")
        do {
            if on {
                let record = CKRecord(recordType: "CoachGrant", recordID: recordID)
                record["coachID"] = id
                record["name"] = name
                _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            } else {
                _ = try await db.modifyRecords(saving: [], deleting: [recordID])
            }
            await loadCoaches()
            return true
        } catch {
            status = "Couldn't change coaches: \(error.localizedDescription)"
            return false
        }
    }

    struct ReportItem: Identifiable {
        let id: String
        /// "photo" (a challenge's photo board) or "profile" (a profile photo).
        let kind: String
        let photoID: String
        let crewID: String
        let senderID: String
        let senderName: String
        let reportedAt: Date
    }

    /// Every report, newest first, minus photos god already removed.
    func reports() async -> [ReportItem] {
        await connect()
        let query = CKQuery(recordType: "Report", predicate: NSPredicate(value: true))
        guard let (results, _) = try? await db.records(matching: query, resultsLimit: 200) else { return [] }
        let removals = CKQuery(recordType: "PhotoRemoval", predicate: NSPredicate(value: true))
        let removed = Set(((try? await db.records(matching: removals, resultsLimit: 400))?.0 ?? [])
            .compactMap { try? $0.1.get() }
            .filter { isModerator(writer(of: $0), leaderID: nil) }
            .compactMap { $0["photoID"] as? String })
        return results.compactMap { try? $0.1.get() }.compactMap { record -> ReportItem? in
            guard let photoID = record["photoID"] as? String, !removed.contains(photoID),
                  let crewID = record["crewID"] as? String, let senderID = record["senderID"] as? String else { return nil }
            return ReportItem(id: record.recordID.recordName, kind: record["kind"] as? String ?? "photo", photoID: photoID, crewID: crewID, senderID: senderID,
                              senderName: record["senderName"] as? String ?? "Crew member",
                              reportedAt: record["reportedAt"] as? Date ?? record.creationDate ?? .now)
        }
        .sorted { $0.reportedAt > $1.reportedAt }
    }
}

// MARK: - Settings → God Mode

struct GodModeSection: View {
    let isOn: Bool
    @AppStorage(NotificationSettings.headCoachNotifyAllActivityKey) private var headCoachAllActivity = false

    var body: some View {
        if isOn {
            Section {
                if GodMode.isOwner {
                    NavigationLink {
                        HeadCoachOverviewView()
                    } label: {
                        Label("All Crew Challenges", systemImage: "eye.fill").font(AppFont.bodyBold)
                    }
                    Toggle(isOn: $headCoachAllActivity) {
                        Label("Notify on all crew activity", systemImage: "bell.badge.fill").font(AppFont.bodyBold)
                    }
                    .onChange(of: headCoachAllActivity) { _, _ in
                        Task { await CrewCloud.shared.subscribeHeadCoachAllActivity() }
                    }
                }
                NavigationLink {
                    GodModeView()
                } label: {
                    Label("Reports", systemImage: "bolt.shield.fill").font(AppFont.bodyBold)
                }
                NavigationLink {
                    UserListView()
                } label: {
                    Label("User List", systemImage: "person.3.sequence.fill").font(AppFont.bodyBold)
                }
                NavigationLink {
                    ApplicationsView()
                } label: {
                    Label("New Crew Members", systemImage: "person.crop.circle.badge.plus").font(AppFont.bodyBold)
                }
                AllCrewsAnnouncementButton()
                if GodMode.isOwner {
                    NavigationLink {
                        AccessTableView()
                    } label: {
                        Label("Access Levels", systemImage: "list.number").font(AppFont.bodyBold)
                    }
                    NavigationLink {
                        MustReadAdminView()
                    } label: {
                        Label("Must-Read Announcements", systemImage: "exclamationmark.bubble.fill").font(AppFont.bodyBold)
                    }
                    NavigationLink {
                        CrewNameView()
                    } label: {
                        Label("Crew Name", systemImage: "character.cursor.ibeam").font(AppFont.bodyBold)
                    }
                    NavigationLink {
                        CoachesView()
                    } label: {
                        Label("Coaches", systemImage: "person.2.badge.gearshape.fill").font(AppFont.bodyBold)
                    }
                }
            } header: {
                // RC.005: User-facing copy is strictly "Head Coach" (never "God Mode").
                Text(GodMode.isOwner ? "Head Coach" : "Coach").font(AppFont.bodyBold).textCase(nil)
            }
        }
    }
}

/// Head Coach (level 255) read visibility across all active challenges — public and private (RC.005).
struct HeadCoachOverviewView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [CrewCloud.HeadCoachChallengeItem] = []
    @State private var loaded = false

    var body: some View {
        List {
            if loaded && items.isEmpty {
                Text("No active crew challenges right now.").font(AppFont.body)
            }
            ForEach(items) { item in
                NavigationLink {
                    HeadCoachChallengeDetailView(item: item)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.listing.info.title).font(AppFont.bodyBold)
                            Spacer()
                            Text(item.isPublic ? "Public" : "Private")
                                .font(AppFont.body)
                                .foregroundStyle(item.isPublic ? .green : .secondary)
                        }
                        Text("Leader: \(item.listing.leaderName)").font(AppFont.body).foregroundStyle(.secondary)
                        Text(item.listing.status + " · " + item.listing.goalsText)
                            .font(AppFont.body).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("All Crew Challenges")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
    }

    private func load() async {
        items = await CrewCloud.shared.allChallengesForHeadCoach()
        loaded = true
    }
}

/// Head Coach read-only view of one challenge's participants and rep logs (RC.005).
struct HeadCoachChallengeDetailView: View {
    let item: CrewCloud.HeadCoachChallengeItem
    @Environment(\.scenePhase) private var scenePhase
    @State private var participants: [(id: String, name: String)] = []
    @State private var logs: [CrewCloud.HeadCoachRepLog] = []
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Text(item.listing.info.title).font(AppFont.heading)
                Text("Leader: \(item.listing.leaderName)").font(AppFont.body)
                Text("Visibility: \(item.isPublic ? "Public" : "Private")").font(AppFont.body)
                Text("Join code: \(Invite.joinCode(for: item.id))").font(AppFont.body)
                Text(item.listing.goalsText).font(AppFont.body).foregroundStyle(.secondary)
            } header: {
                Text("Challenge").font(AppFont.bodyBold).textCase(nil)
            }

            Section {
                if loaded && participants.isEmpty {
                    Text("No participants recorded yet.").font(AppFont.body).foregroundStyle(.secondary)
                }
                ForEach(participants, id: \.id) { member in
                    NavigationLink {
                        ProfileView(target: ProfileTarget(id: member.id, name: member.name), showsDone: false)
                    } label: {
                        Text(member.name).font(AppFont.bodyBold)
                    }
                }
            } header: {
                Text("Participants (\(participants.count))").font(AppFont.bodyBold).textCase(nil)
            }

            Section {
                if loaded && logs.isEmpty {
                    Text("No rep logs yet.").font(AppFont.body).foregroundStyle(.secondary)
                }
                ForEach(logs) { log in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(log.memberName).font(AppFont.bodyBold)
                            Spacer()
                            Text("Day \(log.dayNumber)").font(AppFont.body).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("\(log.reps) reps").font(AppFont.body)
                            if log.complete {
                                Label("Goal met", systemImage: "checkmark.circle.fill")
                                    .font(AppFont.body).foregroundStyle(.green)
                            }
                            Spacer()
                            Text(log.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(AppFont.body).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Rep Logs").font(AppFont.bodyBold).textCase(nil)
            }
        }
        .navigationTitle(item.listing.info.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
    }

    private func load() async {
        async let p = CrewCloud.shared.participants(crewID: item.id)
        async let l = CrewCloud.shared.repLogs(crewID: item.id)
        participants = await p
        logs = await l
        loaded = true
    }
}

private struct GodModeView: View {
    @State private var reports: [CrewCloud.ReportItem] = []
    @State private var loaded = false
    @State private var viewing: CrewCloud.ReportItem?
    @State private var full: UIImage?
    @State private var failed = false

    var body: some View {
        List {
            if loaded && reports.isEmpty {
                Text("No open reports.").font(AppFont.body)
            }
            ForEach(reports) { report in
                Button { viewing = report } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(report.kind == "profile" ? "Profile photo" : "Photo") from \(report.senderName)")
                            .font(AppFont.bodyBold).foregroundStyle(.primary)
                        Text(report.reportedAt.formatted(date: .abbreviated, time: .shortened)).font(AppFont.body)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if failed {
                Text("That didn't go through. Check iCloud in Settings and try again.").font(AppFont.body)
            }
        }
        .navigationTitle("Reports")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $viewing) { report in
            NavigationStack {
                VStack(spacing: 16) {
                    if let full {
                        Image(uiImage: full).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        ProgressView()
                    }
                    Text("From \(report.senderName)").font(AppFont.body)
                    Button(role: .destructive) { Task { await act(report, ban: false) } } label: {
                        Text("Remove Photo").font(AppFont.bodyBold).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    // A ban is per challenge, and a profile photo has none. Block covers the person.
                    if report.kind != "profile" {
                        Button(role: .destructive) { Task { await act(report, ban: true) } } label: {
                            Text("Remove Photo and Ban \(report.senderName)").font(AppFont.bodyBold).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer(minLength: 0)
                }
                .padding()
                .navigationTitle("Report")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { viewing = nil }.font(AppFont.bodyBold)
                    }
                }
                .task { full = await CrewCloud.shared.fullPhoto(report.photoID) }
            }
        }
    }

    private func load() async {
        reports = await CrewCloud.shared.reports()
        loaded = true
    }

    /// God acts like the challenge's leader: a PhotoRemoval, and for a ban a CrewBan.
    private func act(_ report: CrewCloud.ReportItem, ban: Bool) async {
        let photo = CrewPhoto(id: report.photoID, crewID: report.crewID, senderID: report.senderID,
                              senderName: report.senderName, takenAt: report.reportedAt, thumb: nil)
        var done = await CrewCloud.shared.removePhoto(photo)
        if ban { done = await CrewCloud.shared.ban(crewID: report.crewID, memberID: report.senderID, name: report.senderName) && done }
        failed = !done
        viewing = nil
        full = nil
        await load()
    }
}

/// His coaches, each with Remove. New coaches come from a leaderboard row's long-press → Make Coach.
struct CoachesView: View {
    private var cloud = CrewCloud.shared
    @State private var failed = false

    var body: some View {
        List {
            Section {
                if cloud.coaches.isEmpty {
                    Text("No coaches yet.").font(AppFont.body)
                }
                // REM: his word 2026-10-25, the account page is called up "where needed like new crew members or
                // user list or coaches" (UserAccountView.swift). Remove moved to a swipe, since a button inside
                // a row that opens a page doesn't get its own tap.
                ForEach(cloud.coaches.sorted { $0.value < $1.value }, id: \.key) { coach in
                    NavigationLink {
                        UserAccountView(memberID: coach.key)
                    } label: {
                        Text(coach.value).font(AppFont.bodyBold)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            Task { failed = !(await cloud.setCoach(coach.key, name: coach.value, on: false)) }
                        }
                    }
                }
                if failed {
                    Text("That didn't go through. Check iCloud in Settings and try again.").font(AppFont.body)
                }
            } footer: {
                Text("Coaches can moderate every challenge. Tap a coach to open their account. Swipe left to remove one. To add one, set their level to 250 or higher, or long-press their name on any leaderboard and tap Make Coach.")
                    .font(AppFont.body)
            }
        }
        .navigationTitle("Coaches")
        .navigationBarTitleDisplayMode(.inline)
        .task { await cloud.loadCoaches() }
    }
}
