//
//  CrewCloud.swift
//  Rep Crew
//
//  The crew's shared space in iCloud (CloudKit public database, container
//  iCloud.com.accountability.dailyrepcrew). Two record types:
//
//    CrewChallenge  name = crewID. Written by the leader: the challenge plus the IDs of the
//                   crew members checked off for it. A checked member's phone finds it and
//                   offers Accept / Decline.
//    Membership     name = crewID.memberID. Written by whoever joins, so the leader's phone
//                   learns who is in the crew and can offer them a check box next time.
//
//  Development builds use CloudKit's Development environment. TestFlight uses Production,
//  so the schema has to be deployed to Production in the CloudKit Console before upload.
//  REM: the schema is written down in CloudKit-Schema.ckdb (repo root) and imported in the
//  Console, not left to first use: CrewChallenge saves failed BAD_REQUEST, so it never existed.
//

import CloudKit
import Foundation
import Observation
import UIKit

@MainActor @Observable
final class CrewCloud {
    static let shared = CrewCloud()

    private let container = CKContainer(identifier: "iCloud.com.accountability.dailyrepcrew")
    var db: CKDatabase { container.publicCloudDatabase }

    /// This person's iCloud user record name; nil until iCloud answers.
    private(set) var myID: String?
    /// What Settings shows about the connection, in plain words.
    var status = "Checking iCloud…"
    /// Challenges a leader checked you off for that you haven't accepted or declined.
    private(set) var pending: [Invite] = []
    /// People he made coaches, by iCloud ID → name (GodMode.swift). Loaded on connect.
    var coaches: [String: String] = [:]
    /// Coaches' public keys for Coaches-only contact info (ContactSeal.swift). Loaded on connect.
    var coachKeys: [String: Data] = [:]
    /// Set when a coach taps a "joined the crew" notification; Home opens New Crew Members.
    var openNewMembers = false
    /// This phone's member's level, flags and title (Access.swift). Loaded on connect.
    var myAccess = MemberAccess(level: 0, flags: "", title: "")
    /// Head coach only: a level he is trying the app at (HomeTiers.swift → View Home As). nil = himself.
    /// REM: his word, 2026-10-27: "the apple tv follows the iphones view as" · "use cloud kit persistant data
    /// across devices". Saved to his own iCloud (TVShare.swift), so it lasts across launches and devices until
    /// he ends it from the bar on Home. (It was memory-only before; that was Claude's choice, not his rule.)
    var viewAsLevel: Int? {
        didSet {
            guard viewAsLevel != oldValue, !loadingViewAs else { return }
            let level = viewAsLevel
            Task { await saveViewAs(level) }
        }
    }
    /// True while connect() restores View Home As, so the restore isn't saved straight back.
    private var loadingViewAs = false
    /// Other members' levels as last read, by iCloud ID, for the verified seal (VerifiedSeal.swift).
    var knownLevels: [String: Int] = [:]
    /// Photos the head coach set for people, by iCloud ID (Profile.swift). Loaded on connect.
    var avatarOverrides: [String: UIImage] = [:]
    /// Bumped whenever a remote CloudKit push arrives so open views refresh immediately (RC.003).
    var syncRevision: Int = 0

    func connect() async {
        if myID != nil { return }
        do {
            guard try await container.accountStatus() == .available else {
                status = "Not signed in to iCloud. Sign in from the iPhone Settings app to share with your crewmates."
                return
            }
            myID = try await container.userRecordID().recordName
            // Kept so the developer can read his own ID off his phone for god mode (GodMode.swift).
            UserDefaults.standard.set(myID, forKey: "myCloudID")
            await loadCoaches()
            await loadCoachKeys()
            await loadCrewName()
            await loadAccess()
            if GodMode.isRealOwner {
                loadingViewAs = true
                viewAsLevel = await loadViewAs()
                loadingViewAs = false
            }
            await loadAvatarOverrides()
            status = "Connected to iCloud"
        } catch {
            status = "iCloud problem: \(error.localizedDescription)"
        }
    }

    // MARK: Leader

    /// Puts the challenge in the shared space with the checked members' IDs.
    func publish(_ info: Invite.ChallengeInfo, leaderName: String, leaderNumber: Int, testFlight: String, memberIDs: [String], isPublic: Bool) async {
        await connect()
        guard let myID else { return }
        let record = CKRecord(recordType: "CrewChallenge", recordID: CKRecord.ID(recordName: info.crewID))
        record["title"] = info.title
        record["startDay"] = info.startDay
        record["days"] = info.days
        record["goals"] = String(data: (try? JSONEncoder().encode(info.goals)) ?? Data(), encoding: .utf8)
        record["leaderID"] = myID
        record["leaderName"] = leaderName
        record["leaderNumber"] = leaderNumber
        record["testFlight"] = testFlight
        record["memberIDs"] = memberIDs
        record["endsAt"] = Self.endsAt(info)
        record["isPublic"] = isPublic ? 1 : 0
        do {
            _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            // REM: clear only this challenge's own old error. Resetting to "Connected" on any success
            // hid other challenges' failures (2026-10-23: every CrewChallenge save was BAD_REQUEST).
            if status.hasPrefix("Couldn't share \(info.title):") { status = "Connected to iCloud" }
            await refreshMyAccess()   // starting a challenge is level 55 (Access.swift)
        } catch {
            status = "Couldn't share \(info.title): \(error.localizedDescription)"
        }
    }

    /// Makes sure a challenge you started is in the shared space, so the whole crew can see it.
    /// One that's already there keeps its checked members; it only gains an end date if it lacks one.
    func ensurePublished(_ info: Invite.ChallengeInfo, leaderName: String, leaderNumber: Int, testFlight: String, isPublic: Bool) async {
        await connect()
        guard myID != nil else { return }
        do {
            let record = try await db.record(for: CKRecord.ID(recordName: info.crewID))
            let flag = isPublic ? 1 : 0
            guard record["endsAt"] == nil || record["isPublic"] as? Int != flag else { return }
            record["endsAt"] = Self.endsAt(info)
            record["isPublic"] = flag
            _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .changedKeys)
        } catch let error as CKError where error.code == .unknownItem {
            await publish(info, leaderName: leaderName, leaderNumber: leaderNumber, testFlight: testFlight, memberIDs: [], isPublic: isPublic)
        } catch {
            status = "Couldn't share \(info.title): \(error.localizedDescription)"
        }
    }

    /// The moment after a challenge's last day, so finished ones drop off the crew list.
    private static func endsAt(_ info: Invite.ChallengeInfo) -> Date {
        let start = Invite.date(fromDay: info.startDay) ?? .now
        return Calendar.current.date(byAdding: .day, value: info.days, to: start) ?? start
    }

    /// Member: a notification when a leader checks you off on a new challenge.
    /// REM: his "yes add the invite notification" (2026-10-23) — James saw Hannah's invite only on opening the app.
    /// Kept apart from the other subscriptions so one missing type can't sink the others.
    func subscribeToInvites() async {
        await connect()
        guard let myID else { return }
        guard NotificationSettings.isOn(NotificationSettings.invites) else {
            _ = try? await db.modifySubscriptions(saving: [], deleting: [NotificationSettings.invites])
            return
        }
        let subscription = CKQuerySubscription(recordType: "CrewChallenge", predicate: NSPredicate(format: "memberIDs CONTAINS %@", myID),
                                               subscriptionID: "invites", options: [.firesOnRecordCreation])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true   // wakes the app to raise the icon badge (InboxBadge)
        // A key with no translation is used as the format itself, so the record's own fields fill it in.
        info.titleLocalizationKey = "%1$@ invited you to a challenge"
        info.titleLocalizationArgs = ["leaderName"]
        info.alertLocalizationKey = "%1$@ — open Rep Crew to accept it."
        info.alertLocalizationArgs = ["title"]
        info.soundName = "default"
        subscription.notificationInfo = info
        do {
            _ = try await db.modifySubscriptions(saving: [subscription], deleting: [])
        } catch let error as CKError where error.code == .unknownItem || error.code == .partialFailure {
            // Before any challenge is shared there may be no CrewChallenge type; a later launch picks it up.
        } catch {
            status = "Couldn't turn on invite notifications: \(error.localizedDescription)"
        }
    }

    /// Every challenge anyone on the app is running or about to start. His word, 2026-10-22:
    /// "the crew is the app downloader" — everyone who has the app sees every challenge.
    func crewChallenges() async -> [CrewListing] {
        await connect()
        guard myID != nil else { return [] }
        let query = CKQuery(recordType: "CrewChallenge", predicate: NSPredicate(format: "endsAt > %@", Date.now as NSDate))
        do {
            let (results, _) = try await db.records(matching: query, resultsLimit: 200)
            return results.compactMap { try? $0.1.get() }.compactMap { record in
                // Private challenges stay off the list. Records from before the toggle count as public.
                guard record["isPublic"] as? Int != 0, let invite = Self.invite(from: record), let info = invite.challenge else { return nil }
                return CrewListing(info: info, leaderID: invite.fromID ?? "", leaderName: invite.from)
            }
        } catch let error as CKError where error.code == .unknownItem {
            return []   // No challenge has been shared yet, so the record type doesn't exist yet.
        } catch {
            status = "Couldn't load the crew's challenges: \(error.localizedDescription)"
            return []
        }
    }

    /// Everyone who has joined one of your challenges.
    func members() async -> [(id: String, name: String, number: Int)] {
        await connect()
        guard let myID else { return [] }
        let query = CKQuery(recordType: "Membership", predicate: NSPredicate(format: "leaderID == %@", myID))
        do {
            let (results, _) = try await db.records(matching: query)
            return results.compactMap { try? $0.1.get() }.compactMap { record in
                guard let id = record["memberID"] as? String, let name = record["name"] as? String else { return nil }
                return (id, name, record["crewNumber"] as? Int ?? 0)
            }
        } catch let error as CKError where error.code == .unknownItem {
            return []   // No one has joined yet, so the record type doesn't exist yet.
        } catch {
            status = "Couldn't load your crewmates: \(error.localizedDescription)"
            return []
        }
    }

    // MARK: Member

    /// Challenges you were checked off for, minus ones already on this phone or declined.
    func refreshPending(skipping crewIDs: Set<String>) async {
        await connect()
        guard let myID else { return }
        let query = CKQuery(recordType: "CrewChallenge", predicate: NSPredicate(format: "memberIDs CONTAINS %@", myID))
        do {
            let (results, _) = try await db.records(matching: query)
            pending = results.compactMap { try? $0.1.get() }.compactMap(Self.invite(from:))
                .filter { !crewIDs.contains($0.challenge?.crewID ?? "") }
        } catch let error as CKError where error.code == .unknownItem {
            pending = []   // No challenge has been shared yet, so the record type doesn't exist yet.
        } catch {
            status = "Couldn't check for challenges: \(error.localizedDescription)"
        }
    }

    /// Tells the leader's phone you're in. Called when you accept, however the invite arrived.
    func join(crewID: String, leaderID: String, name: String, crewNumber: Int) async {
        await connect()
        guard let myID, leaderID != myID else { return }
        let record = CKRecord(recordType: "Membership", recordID: CKRecord.ID(recordName: "\(crewID).\(myID)"))
        record["crewID"] = crewID
        record["leaderID"] = leaderID
        record["memberID"] = myID
        record["name"] = name
        record["crewNumber"] = crewNumber
        do {
            _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            await refreshMyAccess()   // joining a challenge is level 16 (Access.swift)
        } catch {
            status = "Couldn't tell your crewmates you joined: \(error.localizedDescription)"
        }
        pending.removeAll { $0.challenge?.crewID == crewID }
    }

    func dismissPending(_ crewID: String) {
        pending.removeAll { $0.challenge?.crewID == crewID }
    }

    /// Also read by CrewRestore.swift.
    static func invite(from record: CKRecord) -> Invite? {
        guard let title = record["title"] as? String,
              let startDay = record["startDay"] as? String,
              let days = record["days"] as? Int,
              let goalsText = record["goals"] as? String,
              let goals = try? JSONDecoder().decode([Invite.Goal].self, from: Data(goalsText.utf8)) else { return nil }
        var invite = Invite(from: record["leaderName"] as? String ?? "Your crew leader",
                            crewNumber: record["leaderNumber"] as? Int ?? 0,
                            testFlight: record["testFlight"] as? String ?? "",
                            challenge: .init(crewID: record.recordID.recordName, title: title, startDay: startDay, days: days, goals: goals))
        invite.fromID = record["leaderID"] as? String
        return invite
    }

    // MARK: Join Code Lookup (RC.001)

    /// Finds any active challenge (public or private) matching a 6-character join code or full crewID.
    func findChallenge(byJoinCode rawCode: String) async -> Invite? {
        await connect()
        guard myID != nil else { return nil }
        let normalized = rawCode.filter { $0.isLetter || $0.isNumber }.uppercased()
        guard normalized.count >= 4 else { return nil }
        // Direct exact record lookup first if someone pasted the full crewID.
        if let direct = try? await db.record(for: CKRecord.ID(recordName: rawCode.trimmingCharacters(in: .whitespacesAndNewlines))),
           let invite = Self.invite(from: direct) {
            return invite
        }
        let query = CKQuery(recordType: "CrewChallenge", predicate: NSPredicate(format: "endsAt > %@", Date.now as NSDate))
        guard let (results, _) = try? await db.records(matching: query, resultsLimit: 200) else { return nil }
        for record in results.compactMap({ try? $0.1.get() }) {
            let cleanID = record.recordID.recordName.filter { $0.isLetter || $0.isNumber }.uppercased()
            if cleanID.hasPrefix(normalized), let invite = Self.invite(from: record) {
                return invite
            }
        }
        return nil
    }

    // MARK: Push Subscriptions for Public Challenges & Photos (RC.003)

    /// Saves subscriptions individually so a single missing record type or partial error never blocks others.
    func saveSubscriptionsResiliently(_ subscriptions: [CKQuerySubscription]) async {
        for sub in subscriptions {
            do {
                _ = try await db.modifySubscriptions(saving: [sub], deleting: [])
            } catch let error as CKError where error.code == .unknownItem || error.code == .partialFailure {
                // Record type may not exist yet in Development; next sync picks it up.
            } catch {
                // Keep going so remaining subscriptions still register.
            }
        }
    }

    /// Notifies this phone when a new public challenge is created (RC.003).
    func subscribeToPublicChallenges() async {
        await connect()
        guard myID != nil else { return }
        let id = NotificationSettings.publicChallenges
        guard NotificationSettings.isOn(id) else {
            _ = try? await db.modifySubscriptions(saving: [], deleting: [id])
            return
        }
        let sub = CKQuerySubscription(recordType: "CrewChallenge",
                                      predicate: NSPredicate(format: "isPublic == 1"),
                                      subscriptionID: id,
                                      options: [.firesOnRecordCreation])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        info.titleLocalizationKey = "New public challenge"
        info.alertLocalizationKey = "%1$@ started %2$@"
        info.alertLocalizationArgs = ["leaderName", "title"]
        info.soundName = "default"
        sub.notificationInfo = info
        await saveSubscriptionsResiliently([sub])
    }

    /// Notifies this phone when someone shares a photo in any of your active challenges (RC.003).
    func subscribeToPhotos(crewIDs: [String]) async {
        await connect()
        guard myID != nil else { return }
        let unique = Array(Set(crewIDs)).filter { !$0.isEmpty && NotificationSettings.isOn("crew-\($0)") }
        let subs: [CKQuerySubscription] = unique.map { crewID in
            let sub = CKQuerySubscription(recordType: "CrewPhoto",
                                          predicate: NSPredicate(format: "crewID == %@", crewID),
                                          subscriptionID: "photo-\(crewID)",
                                          options: [.firesOnRecordCreation])
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            info.titleLocalizationKey = "New crew photo"
            info.alertLocalizationKey = "%1$@ shared a photo."
            info.alertLocalizationArgs = ["senderName"]
            info.soundName = "default"
            sub.notificationInfo = info
            return sub
        }
        let keep = Set(subs.map(\.subscriptionID))
        if let existing = try? await db.allSubscriptions() {
            let stale = existing.map(\.subscriptionID).filter { $0.hasPrefix("photo-") && !keep.contains($0) }
            if !stale.isEmpty { _ = try? await db.modifySubscriptions(saving: [], deleting: stale) }
        }
        await saveSubscriptionsResiliently(subs)
    }

    // MARK: Head Coach Visibility & All-Crew Notifications (RC.005)

    struct HeadCoachChallengeItem: Identifiable, Hashable {
        let listing: CrewListing
        let isPublic: Bool
        var id: String { listing.id }
    }

    struct HeadCoachRepLog: Identifiable {
        let id: String
        let memberID: String
        let memberName: String
        let dayNumber: Int
        let reps: Int
        let complete: Bool
        let streak: Int
        let updatedAt: Date
    }

    /// Head Coach (level 255): read visibility across ALL challenges (both public and private).
    func allChallengesForHeadCoach() async -> [HeadCoachChallengeItem] {
        await connect()
        guard GodMode.isOwner else { return [] }
        let query = CKQuery(recordType: "CrewChallenge", predicate: NSPredicate(format: "endsAt > %@", Date.now as NSDate))
        guard let (results, _) = try? await db.records(matching: query, resultsLimit: 200) else { return [] }
        return results.compactMap { try? $0.1.get() }.compactMap { record in
            guard let invite = Self.invite(from: record), let info = invite.challenge else { return nil }
            let listing = CrewListing(info: info, leaderID: invite.fromID ?? "", leaderName: invite.from)
            let isPublic = (record["isPublic"] as? Int ?? 1) != 0
            return HeadCoachChallengeItem(listing: listing, isPublic: isPublic)
        }
        .sorted { $0.listing.info.startDay > $1.listing.info.startDay }
    }

    /// Head Coach (level 255): all participants recorded for a challenge (Membership + Progress).
    func participants(crewID: String) async -> [(id: String, name: String)] {
        await connect()
        guard GodMode.isOwner else { return [] }
        var seen: [String: String] = [:]
        let memQuery = CKQuery(recordType: "Membership", predicate: NSPredicate(format: "crewID == %@", crewID))
        if let (results, _) = try? await db.records(matching: memQuery, resultsLimit: 200) {
            for record in results.compactMap({ try? $0.1.get() }) {
                if let id = record["memberID"] as? String {
                    seen[id] = record["name"] as? String ?? "Crew member"
                }
            }
        }
        let progQuery = CKQuery(recordType: "Progress", predicate: NSPredicate(format: "crewID == %@", crewID))
        if let (results, _) = try? await db.records(matching: progQuery, resultsLimit: 400) {
            for record in results.compactMap({ try? $0.1.get() }) {
                if let id = record["memberID"] as? String, seen[id] == nil {
                    seen[id] = record["name"] as? String ?? "Crew member"
                }
            }
        }
        return seen.map { ($0.key, $0.value) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Head Coach (level 255): all rep logs for a challenge across every day and participant.
    func repLogs(crewID: String) async -> [HeadCoachRepLog] {
        await connect()
        guard GodMode.isOwner else { return [] }
        let query = CKQuery(recordType: "Progress", predicate: NSPredicate(format: "crewID == %@", crewID))
        guard let (results, _) = try? await db.records(matching: query, resultsLimit: 400) else { return [] }
        return results.compactMap { try? $0.1.get() }.compactMap { record in
            guard let memberID = record["memberID"] as? String else { return nil }
            return HeadCoachRepLog(
                id: record.recordID.recordName,
                memberID: memberID,
                memberName: record["name"] as? String ?? "Crew member",
                dayNumber: record["dayNumber"] as? Int ?? 0,
                reps: record["reps"] as? Int ?? 0,
                complete: (record["complete"] as? Int ?? 0) != 0,
                streak: record["streak"] as? Int ?? 0,
                updatedAt: record.modificationDate ?? record.creationDate ?? .now
            )
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Head Coach (level 255): opt-in subscription for all crew activity across challenges
    /// the Head Coach is not directly participating in (RC.005).
    func subscribeHeadCoachAllActivity() async {
        await connect()
        let ids = [NotificationSettings.headCoachProgressSub, NotificationSettings.headCoachMessagesSub]
        guard GodMode.isOwner, NotificationSettings.headCoachNotifyAllActivity else {
            _ = try? await db.modifySubscriptions(saving: [], deleting: ids)
            return
        }
        let progressSub = CKQuerySubscription(recordType: "Progress",
                                              predicate: NSPredicate(value: true),
                                              subscriptionID: NotificationSettings.headCoachProgressSub,
                                              options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        let pInfo = CKSubscription.NotificationInfo()
        pInfo.shouldSendContentAvailable = true
        pInfo.titleLocalizationKey = "Crew rep activity"
        pInfo.alertLocalizationKey = "%1$@ logged reps on Day %2$@"
        pInfo.alertLocalizationArgs = ["name", "dayNumber"]
        pInfo.soundName = "default"
        progressSub.notificationInfo = pInfo

        let msgSub = CKQuerySubscription(recordType: "CrewMessage",
                                         predicate: NSPredicate(format: "toID == %@", CrewMessage.everyone),
                                         subscriptionID: NotificationSettings.headCoachMessagesSub,
                                         options: [.firesOnRecordCreation])
        let mInfo = CKSubscription.NotificationInfo()
        mInfo.shouldSendContentAvailable = true
        mInfo.titleLocalizationKey = "%1$@"
        mInfo.titleLocalizationArgs = ["title"]
        mInfo.alertLocalizationKey = "%1$@"
        mInfo.alertLocalizationArgs = ["text"]
        mInfo.soundName = "default"
        msgSub.notificationInfo = mInfo

        await saveSubscriptionsResiliently([progressSub, msgSub])
    }
}
