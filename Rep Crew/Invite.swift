//
//  Invite.swift
//  Rep Crew
//
//  An invitation travels as a text or email. It carries the sender's TestFlight link, so
//  whoever joins can invite the next person without asking for it (Michael's "hot potato").
//  It can also carry a challenge, which the friend gets on their own phone when they join.
//
//  The join link is repcrew://join?d=<base64url JSON>. No server is involved.
//

import Foundation

struct Invite: Codable, Equatable, Identifiable {
    var id: String { url?.absoluteString ?? from }
    var from: String
    var crewNumber: Int
    var testFlight: String
    var challenge: ChallengeInfo?
    /// The sender's iCloud ID, so joining can tell the sender's phone (nil if iCloud wasn't ready).
    var fromID: String?

    struct ChallengeInfo: Codable, Equatable {
        var crewID: String
        var title: String
        var startDay: String   // yyyy-MM-dd, the sender's calendar day
        var days: Int
        var goals: [Goal]
    }

    struct Goal: Codable, Equatable {
        var name: String
        var target: Int
        /// ExerciseUnit's raw value. Missing on invites made before units, which read as reps.
        var unit: String? = nil
    }

    static let scheme = "repcrew"

    // MARK: Link

    var url: URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "join"
        parts.queryItems = [URLQueryItem(name: "d", value: json.base64URLEncoded)]
        return parts.url
    }

    init(from: String, crewNumber: Int, testFlight: String, challenge: ChallengeInfo?, fromID: String? = nil) {
        self.from = from
        self.crewNumber = crewNumber
        self.testFlight = testFlight
        self.challenge = challenge
        self.fromID = fromID
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "join",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "d" })?.value,
              let data = Data(base64URLEncoded: value),
              let invite = try? JSONDecoder().decode(Invite.self, from: data) else { return nil }
        self = invite
    }

    // MARK: Message

    /// Short 6-character join code derived deterministically from a challenge's crewID (RC.001).
    static func joinCode(for crewID: String) -> String {
        let clean = crewID.filter { $0.isLetter || $0.isNumber }.uppercased()
        return String(clean.prefix(6))
    }

    /// The App Store link once live; while empty on beta builds, invites use the direct TestFlight link.
    static let appStoreLink = ""

    /// The text the share sheet sends (RC.001): short, plain message with the direct TestFlight public
    /// invite link (or App Store link once live), a one-line two-step instruction, and a short join code
    /// so the invited person can join immediately even if a deep link doesn't survive installation.
    func message(isPublic: Bool) -> String {
        let installURL = Self.appStoreLink.isEmpty ? Self.testFlightLink(testFlight) : Self.appStoreLink
        var lines: [String] = []
        if let challenge {
            let goals = challenge.goals.map { $0.exerciseUnit.goalText($0.target, name: $0.name) }.joined(separator: " and ")
            lines.append("\(from) challenged you on Daily Rep Crew: \(challenge.title) (\(goals) a day for \(challenge.days) days, starting \(Self.displayDay(challenge.startDay))).")
        } else {
            lines.append("\(from) invited you to join their crew on Daily Rep Crew.")
        }
        lines.append("")
        if Self.appStoreLink.isEmpty {
            lines.append("1. Install TestFlight first, then tap this link a second time to open Daily Rep Crew: \(installURL)")
        } else {
            lines.append("1. Download Daily Rep Crew: \(installURL)")
        }
        if let challenge {
            let code = Self.joinCode(for: challenge.crewID)
            lines.append("2. Join code: \(code) — open Daily Rep Crew, tap Join with Code, and enter \(code).")
        } else {
            lines.append("2. Open Daily Rep Crew and sign in.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Days

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func dayString(_ date: Date) -> String { dayFormat.string(from: date) }
    static func date(fromDay day: String) -> Date? { dayFormat.date(from: day) }

    private static func displayDay(_ day: String) -> String {
        guard let date = date(fromDay: day) else { return day }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// A TestFlight public link looks like https://testflight.apple.com/join/XXXXXXXX
    /// Rep Crew's own public TestFlight link, used whenever Settings has none — so sharing
    /// always carries a working join link. Matches fluharty.me/support/repcrew.
    static let builtInTestFlight = "https://testflight.apple.com/join/twgbfqUS"

    /// The link from Settings if it's a real TestFlight link, else the built-in one.
    static func testFlightLink(_ setting: String) -> String {
        let trimmed = setting.trimmingCharacters(in: .whitespaces)
        return isTestFlightLink(trimmed) ? trimmed : builtInTestFlight
    }

    static func isTestFlightLink(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)) else { return false }
        return url.scheme == "https" && url.host == "testflight.apple.com" && url.path.hasPrefix("/join/")
    }
}

extension Invite.ChallengeInfo {
    init(_ challenge: Challenge) {
        self.init(crewID: challenge.crewID,
                  title: challenge.title,
                  startDay: Invite.dayString(challenge.startDate),
                  days: challenge.days,
                  goals: challenge.sortedGoals.map { Invite.Goal(name: $0.name, target: $0.dailyTarget, unit: $0.unit == .reps ? nil : $0.unit.rawValue) })
    }
}

/// Keys for the settings every crew member keeps.
enum CrewSettings {
    static let name = "yourName"
    static let testFlight = "testFlightLink"
    static let crewNumber = "crewNumber"
    static let hasJoined = "hasJoinedACrew"
    /// Crew IDs of challenges you declined, newline-separated, so they aren't offered again.
    static let declined = "declinedCrewIDs"
}

private extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
