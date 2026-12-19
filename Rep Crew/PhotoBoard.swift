//
//  PhotoBoard.swift
//  Rep Crew
//
//  A challenge's photo strip. Michael's idea, 2026-10-22: "maybe the crew is at a gym doing
//  challenges together perhaps a crewmember takes a picture of the team on the treadmills or
//  someone doing swiming laps." Anyone in the challenge adds one from the camera or their
//  library; everyone sees the thumbnails; tap one for full size. His word: "i want anyone to be
//  able to long press on a photo or something similar to save to their camera roll".
//
//  Two record types in the crew's iCloud space:
//    CrewPhoto     crewID, senderID, senderName, takenAt, thumb (small JPEG), image (full JPEG).
//    PhotoRemoval  name = removed.<photo ID>; crewID, photoID, removedBy.
//  Whoever posted a photo deletes it outright. The leader can't delete someone else's record
//  in the public database, so the leader leaves a PhotoRemoval and every phone hides the photo
//  — but only when it was the leader who left it. His word: "the leader can kick ban anyone
//  that posts pervy pictures" (kick/ban itself is the next piece).
//

import CloudKit
import Photos
import PhotosUI
import SensitiveContentAnalysis
import SwiftUI

struct CrewPhoto: Identifiable {
    let id: String
    let crewID: String
    let senderID: String
    let senderName: String
    let takenAt: Date
    let thumb: UIImage?
}

// MARK: - Filter

/// Apple guideline 1.2 asks apps with user photos for "a method for filtering objectionable
/// material". This is Apple's own on-device check (SensitiveContentAnalysis). It only runs on a
/// phone where Sensitive Content Warning (or Communication Safety) is turned on — Apple's design,
/// not something an app can switch on. Where it runs: a flagged photo can't be posted, and a
/// flagged photo from someone else stays off your board. Report, Block and the leader's ban
/// cover the rest.
enum ContentFilter {
    static func isSensitive(_ image: UIImage) async -> Bool {
        let analyzer = SCSensitivityAnalyzer()
        guard analyzer.analysisPolicy != .disabled, let cgImage = image.cgImage else { return false }
        return (try? await analyzer.analyzeImage(cgImage))?.isSensitive ?? false
    }
}

// MARK: - iCloud

extension CrewCloud {
    func postPhoto(_ image: UIImage, crewID: String, senderName: String) async -> Bool {
        await postPhotoID(image, crewID: crewID, senderName: senderName) != nil
    }

    /// The same, handing back the photo's ID. An event poster is a CrewPhoto on the events board,
    /// so it needs no new iCloud record type (Events.swift).
    func postPhotoID(_ image: UIImage, crewID: String, senderName: String) async -> String? {
        await connect()
        guard let myID,
              let thumb = Self.jpegFile(image, longestSide: 400),
              let full = Self.jpegFile(image, longestSide: 1600) else { return nil }
        defer { try? FileManager.default.removeItem(at: thumb); try? FileManager.default.removeItem(at: full) }
        let record = CKRecord(recordType: "CrewPhoto")
        record["crewID"] = crewID
        record["senderID"] = myID
        record["senderName"] = senderName
        record["takenAt"] = Date.now
        record["thumb"] = CKAsset(fileURL: thumb)
        record["image"] = CKAsset(fileURL: full)
        do {
            _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            return record.recordID.recordName
        } catch {
            status = "Couldn't share your photo: \(error.localizedDescription)"
            return nil
        }
    }

    /// The challenge's photos, newest first, as thumbnails. `leaderID` empty means you lead it.
    func photos(crewID: String, leaderID: String) async -> [CrewPhoto] {
        await connect()
        guard let myID else { return [] }
        let leader = leaderID.isEmpty ? myID : leaderID
        let query = CKQuery(recordType: "CrewPhoto", predicate: NSPredicate(format: "crewID == %@", crewID))
        let photos: [CrewPhoto]
        do {
            let (results, _) = try await db.records(matching: query, desiredKeys: ["crewID", "senderID", "senderName", "takenAt", "thumb"],
                                                    resultsLimit: 200)
            photos = results.compactMap { try? $0.1.get() }.compactMap(Self.photo(from:))
        } catch let error as CKError where error.code == .unknownItem {
            return []   // No one has posted a photo yet, so the record type doesn't exist yet.
        } catch {
            status = "Couldn't load photos: \(error.localizedDescription)"
            return []
        }
        // Only the leader's removals count.
        var removed: Set<String> = []
        let removals = CKQuery(recordType: "PhotoRemoval", predicate: NSPredicate(format: "crewID == %@", crewID))
        if let (results, _) = try? await db.records(matching: removals) {
            for record in results.compactMap({ try? $0.1.get() }) where isModerator(writer(of: record), leaderID: leader) {
                if let id = record["photoID"] as? String { removed.insert(id) }
            }
        }
        let hide = await hidden(crewID: crewID, leaderID: leader)
        let reported = Blocklist.hiddenPhotos
        var shown: [CrewPhoto] = []
        for photo in photos where !removed.contains(photo.id) && !reported.contains(photo.id) && !hide.contains(photo.senderID) {
            if let thumb = photo.thumb, await ContentFilter.isSensitive(thumb) { continue }
            shown.append(photo)
        }
        return shown.sorted { $0.takenAt > $1.takenAt }
    }

    func fullPhoto(_ id: String) async -> UIImage? {
        // A reported profile photo lives on its Profile record, not a CrewPhoto of its own.
        if id.hasPrefix("profile.") { return await profilePhoto(id) }
        guard let record = try? await db.record(for: CKRecord.ID(recordName: id)),
              let url = (record["image"] as? CKAsset)?.fileURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// Saves the full-size photo to this phone's photo library.
    func savePhotoToLibrary(_ id: String) async -> Bool {
        guard let image = await fullPhoto(id) else { return false }
        return await Self.saveToLibrary(image)
    }

    static func saveToLibrary(_ image: UIImage) async -> Bool {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: image) }
            return true
        } catch {
            return false
        }
    }

    /// Yours: deleted. Someone else's, as leader: hidden from every phone.
    func removePhoto(_ photo: CrewPhoto) async -> Bool {
        await connect()
        guard let myID else { return false }
        do {
            if photo.senderID == myID {
                _ = try await db.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: photo.id)])
            } else {
                let record = CKRecord(recordType: "PhotoRemoval", recordID: CKRecord.ID(recordName: "removed.\(photo.id)"))
                record["crewID"] = photo.crewID
                record["photoID"] = photo.id
                record["removedBy"] = myID
                _ = try await db.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            }
            return true
        } catch {
            status = "Couldn't remove the photo: \(error.localizedDescription)"
            return false
        }
    }

    private static func photo(from record: CKRecord) -> CrewPhoto? {
        guard let crewID = record["crewID"] as? String, let senderID = record["senderID"] as? String else { return nil }
        let thumb = ((record["thumb"] as? CKAsset)?.fileURL).flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
        return CrewPhoto(id: record.recordID.recordName, crewID: crewID, senderID: senderID,
                         senderName: record["senderName"] as? String ?? "Crew member",
                         takenAt: record["takenAt"] as? Date ?? record.creationDate ?? .now, thumb: thumb)
    }

    /// A JPEG no bigger than `longestSide` pixels, written to a temporary file for upload.
    /// Profile photos use it too (Profile.swift).
    static func jpegFile(_ image: UIImage, longestSide: CGFloat) -> URL? {
        let scale = min(1, longestSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.75) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        return (try? data.write(to: url)) == nil ? nil : url
    }
}

// MARK: - On a challenge

struct PhotoBoardSection: View {
    let crewID: String
    /// Empty when you lead the challenge.
    let leaderID: String
    /// Only people in the challenge add photos.
    let canAdd: Bool

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(CrewSettings.name) private var name = ""
    @State private var photos: [CrewPhoto] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var uploading = false
    @State private var uploadStatus = "Sharing your photo…"
    @State private var failed = false
    @State private var viewing: CrewPhoto?
    @State private var saveNote: String?

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        if !crewID.isEmpty {
            Section {
                // One button per row: two buttons sharing a List row both fire on a tap (build 35
                // opened the camera when Choose Photo was tapped, and neither screen worked).
                if canAdd && !CrewCloud.shared.can(.photos) {
                    // Access level or command keys (Access.swift).
                    Text("Your access doesn't include posting photos yet. The head coach can change it.").font(AppFont.body)
                }
                if canAdd && CrewCloud.shared.can(.photos) {
                    if cameraAvailable {
                        Button { CameraPresenter.shared.present { image in Task { await upload(image) } } } label: {
                            Label("Take Photo", systemImage: "camera.fill").font(AppFont.bodyBold)
                        }
                        .disabled(uploading)
                    }
                    PhotosPicker(selection: $picked, maxSelectionCount: 5, matching: .images) {
                        Label("Choose Photos (Up to 5)", systemImage: "photo.on.rectangle.angled").font(AppFont.bodyBold)
                    }
                    .disabled(uploading)
                    ChooseFromMediaButton { _, image in Task { await upload(image) } }
                        .disabled(uploading)
                }
                if uploading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(uploadStatus).font(AppFont.body)
                    }
                } else if failed {
                    Text("It didn't upload. Check iCloud in Settings and try again.").font(AppFont.body)
                }
                if let saveNote { Text(saveNote).font(AppFont.body) }
                if photos.isEmpty {
                    if !canAdd { Text("No photos yet.").font(AppFont.body) }
                } else {
                    // RC.007: Clean adaptive grid of photos; tapping any opens the swipeable gallery.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 140), spacing: 10)], spacing: 10) {
                        ForEach(photos) { photo in
                            Button { viewing = photo } label: { thumbnail(photo) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Photo from \(photo.senderName)")
                                .contextMenu {
                                    Button { Task { await save(photo) } } label: {
                                        Label("Save to Photos", systemImage: "square.and.arrow.down")
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Photos").font(AppFont.bodyBold).textCase(nil)
            }
            .task(id: crewID) { await load() }
            .task(id: CrewCloud.shared.syncRevision) { await load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await load() } }
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                let batch = Array(items.prefix(5))
                picked = []
                Task { await uploadBatch(batch) }
            }
            .sheet(item: $viewing) { photo in
                PhotoGalleryViewer(photos: photos, initialID: photo.id, myID: CrewCloud.shared.myID, isLeader: isLeader) { action, target in
                    await act(action, on: target)
                }
            }
        }
    }

    private func thumbnail(_ photo: CrewPhoto) -> some View {
        Group {
            if let thumb = photo.thumb {
                Image(uiImage: thumb).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(AppFont.heading).foregroundStyle(.secondary)
            }
        }
        .frame(width: 96, height: 96)
        .background(Color.secondary.opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var isLeader: Bool { leaderID.isEmpty || leaderID == CrewCloud.shared.myID || GodMode.isOn }

    /// Carries out what was picked in the photo's menu; true when it worked.
    private func act(_ action: PhotoAction, on photo: CrewPhoto) async -> Bool {
        let done: Bool
        switch action {
        case .remove:
            done = await CrewCloud.shared.removePhoto(photo)
        case .report:
            done = await CrewCloud.shared.report(photo)
            if done { saveNote = "Reported. The developer reviews every report, and the photo is hidden for you." }
        case .block:
            Blocklist.block(photo.senderID, name: photo.senderName)
            done = true
            saveNote = "\(photo.senderName) is blocked. Unblock in Settings."
        case .ban:
            let banned = await CrewCloud.shared.ban(crewID: crewID, memberID: photo.senderID, name: photo.senderName)
            let hiddenPhoto = await CrewCloud.shared.removePhoto(photo)
            done = banned && hiddenPhoto
        }
        if done { await load() }
        return done
    }

    private func save(_ photo: CrewPhoto) async {
        saveNote = "Saving…"
        saveNote = await CrewCloud.shared.savePhotoToLibrary(photo.id)
            ? "Saved to Photos."
            : "It wasn't saved. Allow Rep Crew to add photos in the iPhone Settings app."
    }

    private func load() async {
        photos = await CrewCloud.shared.photos(crewID: crewID, leaderID: leaderID)
    }

    private func upload(_ image: UIImage) async {
        uploading = true
        uploadStatus = "Sharing your photo…"
        failed = false
        saveNote = nil
        if await ContentFilter.isSensitive(image) {
            saveNote = "This photo can't be shared with the crew."
            uploading = false
            return
        }
        let me = name.trimmingCharacters(in: .whitespaces)
        if await CrewCloud.shared.postPhoto(image, crewID: crewID, senderName: me.isEmpty ? "A crew member" : me) {
            await load()
        } else {
            failed = true
        }
        uploading = false
    }

    /// Uploads up to 5 JPEG-compressed photos in sequence (RC.007).
    private func uploadBatch(_ items: [PhotosPickerItem]) async {
        uploading = true
        failed = false
        saveNote = nil
        let me = name.trimmingCharacters(in: .whitespaces)
        let sender = me.isEmpty ? "A crew member" : me
        var uploadedCount = 0
        var skippedSensitive = 0
        for (index, item) in items.prefix(5).enumerated() {
            uploadStatus = items.count > 1 ? "Sharing photo \(index + 1) of \(items.count)…" : "Sharing your photo…"
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else { continue }
            if await ContentFilter.isSensitive(image) {
                skippedSensitive += 1
                continue
            }
            if await CrewCloud.shared.postPhoto(image, crewID: crewID, senderName: sender) {
                uploadedCount += 1
            } else {
                failed = true
            }
        }
        if skippedSensitive > 0 {
            saveNote = skippedSensitive == 1 ? "1 photo couldn't be shared with the crew." : "\(skippedSensitive) photos couldn't be shared with the crew."
        }
        if uploadedCount > 0 { await load() }
        uploading = false
    }
}

enum PhotoAction: String, Identifiable {
    case remove, report, block, ban
    var id: String { rawValue }
}

/// Swipeable full-screen gallery for challenge photos with visible labeled actions (RC.007, zero ⋯ menu).
private struct PhotoGalleryViewer: View {
    @Environment(\.dismiss) private var dismiss
    let photos: [CrewPhoto]
    let myID: String?
    let isLeader: Bool
    let perform: (PhotoAction, CrewPhoto) async -> Bool

    @State private var selectedID: String
    @State private var fullImages: [String: UIImage] = [:]
    @State private var confirming: PhotoAction?
    @State private var failed = false
    @State private var saveNote: String?

    init(photos: [CrewPhoto], initialID: String, myID: String?, isLeader: Bool, perform: @escaping (PhotoAction, CrewPhoto) async -> Bool) {
        self.photos = photos
        self.myID = myID
        self.isLeader = isLeader
        self.perform = perform
        _selectedID = State(initialValue: initialID)
    }

    private var currentPhoto: CrewPhoto? {
        photos.first { $0.id == selectedID } ?? photos.first
    }

    private var currentIsMine: Bool {
        guard let photo = currentPhoto else { return false }
        return photo.senderID == myID
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    TabView(selection: $selectedID) {
                        ForEach(photos) { photo in
                            VStack(spacing: 10) {
                                if let image = fullImages[photo.id] ?? photo.thumb {
                                    Image(uiImage: image).resizable().scaledToFit()
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .frame(maxHeight: 380)
                                }
                                if fullImages[photo.id] == nil { ProgressView() }
                                Text("\(photo.senderName) · \(photo.takenAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(AppFont.body)
                            }
                            .tag(photo.id)
                            .task {
                                if fullImages[photo.id] == nil, let loaded = await CrewCloud.shared.fullPhoto(photo.id) {
                                    fullImages[photo.id] = loaded
                                }
                            }
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
                    .frame(height: 440)

                    if let saveNote { Text(saveNote).font(AppFont.body) }
                    if failed {
                        Text("That didn't go through. Check iCloud in Settings and try again.").font(AppFont.body)
                    }

                    if let photo = currentPhoto {
                        VStack(spacing: 10) {
                            Button {
                                guard let full = fullImages[photo.id] else { return }
                                Task {
                                    saveNote = await CrewCloud.saveToLibrary(full)
                                        ? "Saved to Photos."
                                        : "It wasn't saved. Allow Rep Crew to add photos in the iPhone Settings app."
                                }
                            } label: {
                                Label("Save to Photos", systemImage: "square.and.arrow.down")
                                    .font(AppFont.bodyBold).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(fullImages[photo.id] == nil)

                            if currentIsMine || isLeader {
                                Button(role: .destructive) { confirming = .remove } label: {
                                    Label("Remove Photo", systemImage: "trash")
                                        .font(AppFont.bodyBold).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }

                            if !currentIsMine {
                                Button { confirming = .report } label: {
                                    Label("Report Photo", systemImage: "exclamationmark.bubble")
                                        .font(AppFont.bodyBold).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)

                                Button(role: .destructive) { confirming = .block } label: {
                                    Label("Block \(photo.senderName)", systemImage: "hand.raised.fill")
                                        .font(AppFont.bodyBold).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)

                                if isLeader {
                                    Button(role: .destructive) { confirming = .ban } label: {
                                        Label("Remove Photo and Ban \(photo.senderName)", systemImage: "person.fill.xmark")
                                            .font(AppFont.bodyBold).frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(photos.count > 1 ? "Photos (\(photos.count))" : "Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.font(AppFont.bodyBold)
                }
            }
            .confirmationDialog(question, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { action in
                Button(buttonTitle(action), role: .destructive) {
                    guard let photo = currentPhoto else { return }
                    Task { if await perform(action, photo) { dismiss() } else { failed = true } }
                }
            }
        }
    }

    private var question: String {
        let sender = currentPhoto?.senderName ?? "this member"
        switch confirming {
        case .remove: return "Remove this photo for the whole crew?"
        case .report: return "Report this photo to the developer?"
        case .block: return "Block \(sender)?"
        case .ban: return "Remove this photo and ban \(sender) from the challenge?"
        case nil: return ""
        }
    }

    private func buttonTitle(_ action: PhotoAction) -> String {
        switch action {
        case .remove: return "Remove Photo"
        case .report: return "Report"
        case .block: return "Block"
        case .ban: return "Remove and Ban"
        }
    }
}

/// The camera, for a photo taken on the spot. Presented from the window's top screen, not from
/// inside the List: build 36 showed the camera and then lost it a moment later, because a
/// presentation hung on a List row goes away when the list redraws.
final class CameraPresenter: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    static let shared = CameraPresenter()
    private var onImage: ((UIImage) -> Void)?

    @MainActor func present(onImage: @escaping (UIImage) -> Void) {
        guard let top = Self.topScreen() else { return }
        self.onImage = onImage
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        top.present(picker, animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true)
        if let image { onImage?(image) }
        onImage = nil
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        onImage = nil
    }

    /// Also where Contacts and Messages are presented from (Profile.swift).
    @MainActor static func topScreen() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
