/// Captured once at the footer. Never resolve a different destination from a later selection.
struct RecordingTarget: Equatable, Identifiable {
    let account: String
    let subjectId: String
    var id: String { subjectId }
}

enum RecordingAccess: Equatable {
    case signUp
    case denied(String)
    case allowed(RecordingTarget)

    static let choose = "サンプルには録音できません。録音する分析対象を選んでください"
    static let add = "サンプルには録音できません。録音する分析対象を追加してください"
    static let changed = "アカウントまたは分析対象が変わりました。もう一度お試しください。"

    static func resolve(signedIn: Bool, canWrite: Bool, account: String?, loadedFor: String?,
                        selected: String?, subjects: [SubjectEntry]?) -> Self {
        guard signedIn else { return .signUp }
        // The same id comes in capitals from the login and in small letters from the profile
        guard canWrite, let account, !account.isEmpty, account.lowercased() == loadedFor?.lowercased(),
              let subjects else {
            return .denied("会員情報と分析対象を確認できません。もう一度お試しください")
        }
        let entry = subjects.first { $0.subjectId == selected }
        if selected == SubjectManager.sampleSubjectID || entry?.isDemo == true {
            let hasTarget = subjects.contains { $0.canRecord && $0.subjectId != SubjectManager.sampleSubjectID }
            return .denied(hasTarget ? choose : add)
        }
        guard let entry, !entry.subjectId.isEmpty else {
            return .denied(subjects.contains(where: { $0.canRecord })
                ? "録音する分析対象を選んでください" : "録音する分析対象を追加してください")
        }
        guard entry.canRecord else {
            return .denied("この分析対象は閲覧のみです。録音は、録音・編集できる人が行います")
        }
        return .allowed(RecordingTarget(account: account, subjectId: entry.subjectId))
    }
}
