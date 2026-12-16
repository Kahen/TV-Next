import Foundation

extension DanmakuOptions {
    /// Apply display filters before any line is assigned to a comment.
    func renderableComments(_ comments: [DanmakuComment]) -> [DanmakuComment] {
        guard enabled else { return [] }
        return filteredComments(comments)
    }

    func transcriptRows(_ comments: [DanmakuComment], query: String) -> [NativeDanmakuTranscriptRow] {
        let term = String(query.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = filteredComments(Array(comments.prefix(20_000))).compactMap { comment -> NativeDanmakuTranscriptRow? in
            let position = comment.time + offset
            guard position.isFinite, position >= 0,
                  term.isEmpty || comment.text.localizedCaseInsensitiveContains(term) else { return nil }
            return NativeDanmakuTranscriptRow(position: position, text: comment.text)
        }.sorted { $0.position < $1.position }
        var second = -Double.infinity
        var seen = Set<Data>()
        return rows.filter { row in
            let adjustedSecond = floor(row.position)
            if adjustedSecond != second {
                second = adjustedSecond
                seen.removeAll(keepingCapacity: true)
            }
            return seen.insert(Data(row.text.utf8)).inserted
        }
    }

    private func filteredComments(_ comments: [DanmakuComment]) -> [DanmakuComment] {
        guard visibleModeMask != 0 else { return [] }
        let words = blocked.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return comments.filter { comment in
            guard let mode = NativeDanmakuMode(rawValue: comment.mode), shows(mode) else { return false }
            return !words.contains { comment.text.contains($0) }
        }
    }
}


struct NativeDanmakuTranscriptRow: Equatable {
    let position: Double
    let text: String
}

struct NativeScheduledDanmaku {
    let comment: DanmakuComment
    let lane: Int
    let width: Double
    let end: Double
}

extension DanmakuOptions {
    /// Parsers and combined tracks provide comments sorted by media time.
    func scheduleDanmaku(_ comments: [DanmakuComment], width: Double, lanes: Int,
                         measure: (String) -> Double) -> [NativeScheduledDanmaku] {
        let visible = renderableComments(comments)
        guard !visible.isEmpty, lanes > 0 else { return [] }
        var scrolling = [NativeScheduledDanmaku?](repeating: nil, count: availableLanes(lanes, for: .scroll))
        var top = Array(repeating: -Double.infinity, count: availableLanes(lanes, for: .top))
        var bottom = Array(repeating: -Double.infinity, count: availableLanes(lanes, for: .bottom))
        var result: [NativeScheduledDanmaku] = []
        // Each lifetime class expires in start order. Advance its head without shifting arrays.
        var fixedEnds: [Double] = [], scrollingEnds: [Double] = []
        var fixedHead = 0, scrollingHead = 0
        for comment in visible {
            while fixedHead < fixedEnds.count && fixedEnds[fixedHead] <= comment.time { fixedHead += 1 }
            while scrollingHead < scrollingEnds.count && scrollingEnds[scrollingHead] <= comment.time { scrollingHead += 1 }
            let active = fixedEnds.count - fixedHead + scrollingEnds.count - scrollingHead
            guard active < effectiveMaxOnScreen else { continue }
            let textWidth = max(1, measure(comment.text))
            let fixed = comment.mode == 4 || comment.mode == 5
            let end = comment.time + (fixed ? effectiveFixedDuration : duration)
            let lane: Int?
            if comment.mode == 4 {
                lane = bottom.firstIndex { $0 <= comment.time }
                if let lane { bottom[lane] = end }
            } else if comment.mode == 5 {
                lane = top.firstIndex { $0 <= comment.time }
                if let lane { top[lane] = end }
            } else {
                lane = scrolling.firstIndex { previous in
                    guard let previous else { return true }
                    let gap = max(previous.width / ((width + previous.width) / duration),
                                  duration - width / ((width + textWidth) / duration))
                    return previous.end <= comment.time ||
                        previous.comment.mode == comment.mode && comment.time - previous.comment.time >= gap
                }
            }
            guard let lane else { continue }
            let item = NativeScheduledDanmaku(comment: comment, lane: lane, width: textWidth, end: end)
            result.append(item)
            if fixed { fixedEnds.append(end) }
            else {
                scrollingEnds.append(end)
                scrolling[lane] = item
            }
        }
        return result
    }
}
