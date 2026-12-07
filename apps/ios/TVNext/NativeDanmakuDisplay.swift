import Foundation

extension DanmakuOptions {
    /// Apply display filters before any line is assigned to a comment.
    func renderableComments(_ comments: [DanmakuComment]) -> [DanmakuComment] {
        guard enabled, visibleModeMask != 0 else { return [] }
        let words = blocked.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return comments.filter { comment in
            guard let mode = NativeDanmakuMode(rawValue: comment.mode), shows(mode) else { return false }
            return !words.contains { comment.text.contains($0) }
        }
    }
}
