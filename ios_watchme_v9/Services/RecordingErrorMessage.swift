import Foundation

/// iOSのエラー文は言語やエラーの種類によって末尾の句点が異なる。
func recordingErrorMessage(_ reason: String, guidance: String) -> String {
    var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("。") {
        text.removeLast()
    }
    guard let last = text.last else { return guidance }
    let separator = ".!?！？".contains(last) ? " " : "。"
    return text + separator + guidance
}
