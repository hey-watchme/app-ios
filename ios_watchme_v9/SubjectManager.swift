//
//  SubjectManager.swift
//  ios_watchme_v9
//
//  The subjects (observed people) the signed-in user can see, and which one is on screen.
//  Recordings and results belong to a subject (platform docs/product/accounts-subjects-devices.md).
//  The list comes from subject_members (who is linked to which subject) joined with subjects;
//  the shared sample is added at the end. Signed-out visitors see only the sample.
//

import SwiftUI
import Foundation
import UIKit
import Supabase

final class SubjectManager: ObservableObject {
    // MARK: - Constants

    /// The shared sample (subjects.is_demo). Everyone can read it; nobody can change it.
    static let sampleSubjectID = "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d"

    // MARK: - State

    enum SubjectState: Equatable {
        case idle
        case loading
        case available([SubjectEntry])   // zero or more, the sample included
        case error(String)
    }

    @Published var state: SubjectState = .idle
    @Published var selectedSubjectID: String? = nil

    /// The subjects in the list (the sample included).
    var subjects: [SubjectEntry] {
        if case .available(let subjects) = state { return subjects }
        return []
    }

    /// The user's own subjects (the sample excluded).
    var ownSubjects: [SubjectEntry] { subjects.filter { !$0.isDemo } }

    var hasOwnSubjects: Bool { !ownSubjects.isEmpty }

    var selectedEntry: SubjectEntry? {
        guard let id = selectedSubjectID else { return nil }
        return subjects.first(where: { $0.subjectId == id })
    }

    var selectedSubject: Subject? { selectedEntry?.subject }

    /// Loaded and something selected.
    var isReady: Bool {
        guard case .available = state else { return false }
        return selectedSubjectID != nil
    }

    /// The sample is on screen.
    var isSampleSelected: Bool { selectedEntry?.isDemo ?? (selectedSubjectID == Self.sampleSubjectID) }

    /// What follows the sample's name on screen, so nobody takes it for a real person: "（見本）".
    /// Empty for one's own subjects, and while screenshots for the store and the site are taken.
    var sampleNameSuffix: String { isSampleSelected && !Showcase.isOn ? "（見本）" : "" }

    private(set) var loadedForAccount: String?

    /// Used only for the explicit return-from-sample banner action.
    var ownRecordingSubject: SubjectEntry? {
        ownSubjects.first(where: { $0.canRecord })
    }

    // The key keeps its old name so the selection survives the update (same id value).
    private let selectedSubjectIDKey = "watchme_selected_device_id"

    private let clients: SupabaseClientManager
    /// Moves on with every load and every change of account; what an older load brings is dropped.
    private var loadId = UUID()

    init(clients: SupabaseClientManager = .shared) {
        self.clients = clients
        if let saved = UserDefaults.standard.string(forKey: selectedSubjectIDKey) {
            selectedSubjectID = saved
        }
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("APNsTokenReceived"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let token = notification.userInfo?["token"] as? String else { return }
            self?.saveAPNsTokenToSupabase(token)
        }
    }

    // MARK: - Loading

    /// Load the user's subjects (and the sample) and keep a valid selection. False when they could not be
    /// loaded, or `userId` is not the member on screen (any more).
    @discardableResult
    func loadSubjects(for userId: String) async -> Bool {
        let id = await MainActor.run { () -> UUID? in
            guard clients.isShown(userId) else { return nil }
            state = .loading
            loadId = UUID()
            return loadId
        }
        guard let id else { return false }
        do {
            let subjects = try await fetchSubjects(userId: userId)
            return await MainActor.run {
                guard id == loadId else { return false }
                loadedForAccount = userId
                state = .available(subjects)
                // The sample shown in sample mode (signed out) is never saved; after signing in
                // it must not stay selected. A choice the user made while signed in is saved.
                let saved = UserDefaults.standard.string(forKey: selectedSubjectIDKey)
                let carriedOverSample = selectedSubjectID == Self.sampleSubjectID && saved != Self.sampleSubjectID
                if selectedSubjectID == nil || carriedOverSample
                    || !subjects.contains(where: { $0.subjectId == selectedSubjectID }) {
                    selectedSubjectID = defaultSelection(from: subjects)
                }
                return true
            }
        } catch {
            print("❌ Failed to load subjects: \(error)")
            await MainActor.run {
                if id == loadId { state = .error(error.localizedDescription) }
            }
            return false
        }
    }

    /// Show the sample to a signed-out visitor. It is read with the anon key (RLS lets anon
    /// read the sample only). The selection is not saved, so a later sign-in starts on the
    /// user's own subject.
    func loadSampleForGuest() async {
        let id = await MainActor.run { () -> UUID? in
            guard clients.member == nil else { return nil }
            if case .available(let current) = state,
               current.count == 1, current.first?.isDemo == true,
               selectedSubjectID == current.first?.subjectId {
                return nil
            }
            if case .available = state {} else { state = .loading }
            loadId = UUID()
            return loadId
        }
        guard let id else { return }

        do {
            let sample = try await fetchSample()
            await MainActor.run {
                guard id == loadId else { return }
                // The list and the selection together, so the dashboard is laid out once.
                loadedForAccount = nil
                state = .available(sample.map { [$0] } ?? [])
                selectedSubjectID = sample?.subjectId
            }
        } catch {
            print("❌ Failed to load the sample: \(error)")
            await MainActor.run {
                guard id == loadId else { return }
                state = .error("サンプルを読み込めませんでした。通信状況を確かめてください。")
            }
        }
    }

    private func fetchSubjects(userId: String) async throws -> [SubjectEntry] {
        guard let database = try await clients.database(as: userId) else { throw CancellationError() }
        let rows: [MemberRow] = try await database
            .from("subject_members")
            .select("role, subjects(\(SubjectRow.fields))")
            .eq("user_id", value: userId)
            .execute()
            .value

        var subjects = rows.map {
            SubjectEntry(subject: $0.subjects.subject, role: $0.role,
                         timezone: $0.subjects.timezone, isDemo: $0.subjects.isDemo)
        }
        .sorted { ($0.subject.createdAt ?? "") < ($1.subject.createdAt ?? "") }

        // Signed-in users can open the sample too. It is not linked to the account (no
        // role, so it cannot be edited or recorded to).
        if !subjects.contains(where: { $0.isDemo }), let sample = try? await fetchSample() {
            subjects.append(sample)
        }
        return subjects
    }

    private func fetchSample() async throws -> SubjectEntry? {
        let rows: [SubjectRow] = try await clients.client
            .from("subjects")
            .select(SubjectRow.fields)
            .eq("subject_id", value: Self.sampleSubjectID)
            .execute()
            .value
        return rows.first.map { SubjectEntry(subject: $0.subject, role: nil, timezone: $0.timezone, isDemo: true) }
    }

    private func defaultSelection(from subjects: [SubjectEntry]) -> String? {
        if let saved = UserDefaults.standard.string(forKey: selectedSubjectIDKey),
           subjects.contains(where: { $0.subjectId == saved }) {
            return saved
        }
        return (subjects.first(where: { $0.role == "owner" && !$0.isDemo })
                ?? subjects.first(where: { !$0.isDemo }))?.subjectId
    }

    // MARK: - Changes

    /// Add a subject: the subject and the caller's membership in one call (create_subject).
    /// Returns its id. The profile fields are written afterwards with a normal update.
    /// For `userId` and nobody else; the member on screen when it is left out.
    @discardableResult
    func createSubject(name: String = "", as userId: String? = nil) async throws -> String {
        guard let userId = userId ?? clients.member, let database = try await clients.database(as: userId) else {
            throw SubjectManagerError.noSubjectReturned
        }
        let id: String = try await database
            .rpc("create_subject", params: CreateSubjectParams(p_name: name, p_timezone: TimeZone.current.identifier))
            .execute()
            .value
        guard !id.isEmpty else { throw SubjectManagerError.noSubjectReturned }
        return id
    }

    // MARK: - Sharing

    /// An owner makes a one-time invite for `role` ("owner" or "viewer"), valid 30 minutes.
    func createInvite(subjectId: String, role: String) async throws -> SubjectInvite {
        let rows: [SubjectInvite] = try await supabase
            .rpc("create_subject_invite", params: InviteParams(p_subject_id: subjectId, p_role: role))
            .execute()
            .value
        guard let invite = rows.first else { throw SubjectManagerError.noInviteReturned }
        return invite
    }

    /// Join the subject an invite is for, as `userId` and nobody else. Returns its id.
    private func acceptInvite(code: String, userId: String) async throws -> String {
        do {
            guard let database = try await clients.database(as: userId) else {
                throw SubjectManagerError.accountChanged
            }
            let id: String = try await database
                .rpc("accept_subject_invite", params: AcceptParams(p_code: code))
                .execute()
                .value
            return id
        } catch let error as SubjectManagerError {
            throw error
        } catch {
            throw Self.inviteError(for: error)
        }
    }

    /// Accept an invite, reload the list and show the joined subject. Returns its name.
    /// Only after the person agreed (Services/InviteConfirmation.swift).
    /// `isCurrent`: whether `userId` is still signed in; another account's screen is left alone.
    func join(code: String, userId: String, isCurrent: @MainActor () -> Bool) async throws -> String {
        let id = try await acceptInvite(code: code, userId: userId)
        guard await isCurrent() else { throw SubjectManagerError.accountChanged }
        await loadSubjects(for: userId)
        guard await isCurrent() else { throw SubjectManagerError.accountChanged }
        return await MainActor.run {
            selectSubject(id)
            return subjects.first(where: { $0.subjectId.lowercased() == id.lowercased() })?.displayName ?? "分析対象"
        }
    }

    /// Who is linked to a subject (owners first).
    func members(of subjectId: String) async throws -> [SubjectMember] {
        try await supabase
            .rpc("list_subject_members", params: MembersParams(p_subject_id: subjectId))
            .execute()
            .value
    }

    static func inviteError(for error: Error) -> SubjectManagerError {
        let text = String(describing: error)
        if text.contains("invite expired") {
            return .inviteRejected("この招待は期限が切れています。招待した人に新しい QR を出してもらってください。")
        }
        // Also when the first try got through and only its answer was lost
        if text.contains("invite already used") {
            return .inviteRejected("この招待は使用済みです。「分析対象」の一覧に追加されていなければ、招待した人に新しい QR を出してもらってください。")
        }
        if text.contains("invite not found") { return .inviteRejected("この QR の招待が見つかりませんでした。") }
        return .inviteFailed
    }

    func selectSubject(_ subjectId: String?) {
        selectedSubjectID = subjectId
        if let subjectId {
            UserDefaults.standard.set(subjectId, forKey: selectedSubjectIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: selectedSubjectIDKey)
        }
    }

    /// Drop a deleted (or left) subject from the list and move the selection.
    @MainActor
    func forgetSubject(_ subjectId: String) {
        let remaining = subjects.filter { $0.subjectId != subjectId }
        state = .available(remaining)
        if selectedSubjectID == subjectId {
            selectSubject(defaultSelection(from: remaining))
        }
    }

    /// Put a just-uploaded avatar into the list, so the header and the subject screen
    /// update before the network reload.
    @MainActor
    func applySubjectAvatar(subjectId: String, avatarUrl: String) {
        guard case .available(let current) = state else { return }
        state = .available(current.map { entry in
            guard entry.subjectId.lowercased() == subjectId.lowercased() else { return entry }
            var copy = entry
            copy.subject = entry.subject.withAvatarUrl(avatarUrl)
            return copy
        })
    }

    @MainActor
    func clearState() {
        loadId = UUID()
        loadedForAccount = nil
        state = .idle
        selectedSubjectID = nil
        UserDefaults.standard.removeObject(forKey: selectedSubjectIDKey)
    }

    @MainActor
    func resetState() {
        clearState()
    }

    // MARK: - Time zone

    /// The selected subject's time zone (days are grouped in it), else the phone's.
    var selectedTimezone: TimeZone {
        selectedSubjectID.map { getTimezone(for: $0) } ?? TimeZone.current
    }

    var subjectCalendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = selectedTimezone
        return calendar
    }

    func getTimezone(for subjectId: String) -> TimeZone {
        if let name = subjects.first(where: { $0.subjectId == subjectId })?.timezone,
           let zone = TimeZone(identifier: name) {
            return zone
        }
        return TimeZone.current
    }

    // MARK: - APNs token

    private func saveAPNsTokenToSupabase(_ token: String) {
        guard let userId = UserDefaults.standard.string(forKey: "current_user_id") else {
            UserDefaults.standard.set(token, forKey: "pending_apns_token")
            return
        }
        Task {
            do {
                guard let database = try await clients.database(as: userId) else {
                    // Not signed in as them (yet): saved after the next sign-in or restore
                    UserDefaults.standard.set(token, forKey: "pending_apns_token")
                    return
                }
                try await database
                    .from("users")
                    .update(["apns_token": token, "apns_environment": PushPermission.environment])
                    .eq("user_id", value: userId)
                    .execute()
                UserDefaults.standard.removeObject(forKey: "pending_apns_token")
            } catch {
                print("❌ Failed to save the APNs token: \(error)")
            }
        }
    }
}

// MARK: - Models

/// One subject in the list: the profile, the user's role, and what the app needs to show it.
struct SubjectEntry: Equatable {
    var subject: Subject
    let role: String?          // "owner" / "viewer"; nil for the sample
    let timezone: String?      // IANA name (e.g. "Asia/Tokyo")
    let isDemo: Bool

    var subjectId: String { subject.subjectId }

    /// Name for display; an unnamed subject (name '') shows as 名称未設定.
    var displayName: String {
        let name = (subject.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "名称未設定" : name
    }

    var isOwner: Bool { role == "owner" && !isDemo }
    /// Shared with this account to look at only: no recording, editing or answering.
    var isViewer: Bool { role == "viewer" && !isDemo }

    var canEditSubject: Bool { isOwner }
    var canRecord: Bool { isOwner }
    var canDeleteSubject: Bool { role != nil && !isDemo }
}

/// Someone linked to a subject (list_subject_members).
struct SubjectMember: Decodable, Identifiable, Equatable {
    let userId: String
    let name: String
    let role: String
    let isMe: Bool

    var id: String { userId }
    var isOwner: Bool { role == "owner" }
    var displayName: String { name.isEmpty ? "名前未設定のアカウント" : name }

    enum CodingKeys: String, CodingKey {
        case userId = "user_id", name, role, isMe = "is_me"
    }
}

/// A one-time invite (create_subject_invite). The QR carries `url`.
struct SubjectInvite: Decodable, Equatable {
    let code: String
    let expiresAt: Date

    enum CodingKeys: String, CodingKey { case code, expiresAt = "expires_at" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        let raw = try c.decode(String.self, forKey: .expiresAt)
        expiresAt = SubjectInvite.parseDate(raw) ?? Date().addingTimeInterval(30 * 60)
    }

    var url: String { "watchme://invite?code=\(code)" }

    /// The code in a scanned QR or an opened link (watchme://invite?code=...), if it is one.
    static func code(in text: String) -> String? {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "watchme", components.host == "invite",
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value,
              code.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil
        else { return nil }
        return code
    }

    private static func parseDate(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: raw)
    }
}

/// A subjects row with the columns Subject does not carry.
private struct SubjectRow: Decodable {
    static let fields = "subject_id,name,age,gender,avatar_url,created_by_user_id,created_at,updated_at,timezone,is_demo"
    let subject: Subject
    let timezone: String?
    let isDemo: Bool

    enum CodingKeys: String, CodingKey {
        case timezone
        case isDemo = "is_demo"
    }

    init(from decoder: Decoder) throws {
        subject = try Subject(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timezone = try container.decodeIfPresent(String.self, forKey: .timezone)
        isDemo = try container.decodeIfPresent(Bool.self, forKey: .isDemo) ?? false
    }
}

private struct MemberRow: Decodable {
    let role: String?
    let subjects: SubjectRow
}

/// Parameters of the create_subject() database function.
private struct CreateSubjectParams: Encodable {
    let p_name: String
    let p_timezone: String
}

private struct InviteParams: Encodable {
    let p_subject_id: String
    let p_role: String
}

private struct AcceptParams: Encodable {
    let p_code: String
}

private struct MembersParams: Encodable {
    let p_subject_id: String
}

enum SubjectManagerError: Error, LocalizedError {
    case noSubjectReturned
    case noInviteReturned
    /// The invite can never be used (any more)
    case inviteRejected(String)
    /// It could not be sent or answered; trying again may help
    case inviteFailed
    case accountChanged

    var canRetry: Bool { if case .inviteFailed = self { return true } else { return false } }

    var errorDescription: String? {
        switch self {
        case .noSubjectReturned: return "分析対象の登録に失敗しました"
        case .noInviteReturned: return "招待を作れませんでした"
        case .inviteRejected(let message): return message
        case .inviteFailed: return "招待を受けられませんでした。通信状況を確かめて、もう一度お試しください。"
        case .accountChanged: return "ログイン中のアカウントが変わりました。もう一度 QR を読んでください。"
        }
    }
}

/// Taking the screenshots for the store, the site and the handouts from the sample (platform
/// docs/marketing/showcase-family.md): launched with `-showcase YES`, the sample shows without its
/// banner and without "（見本）" after its name. Users cannot pass launch arguments, so their screens never change.
enum Showcase {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "showcase") }
}
