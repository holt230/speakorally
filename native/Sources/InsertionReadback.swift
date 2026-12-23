import Foundation

enum InsertionReadback {
    private static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func sameText(_ first: String, _ second: String) -> Bool { normalized(first) == normalized(second) }

    /// A matching value must demonstrate a change, even after line-ending normalization.
    static func matchesWholeValue(original: String, expected: String, observed: String?) -> Bool {
        guard let observed else { return false }
        let before = normalized(original)
        let wanted = normalized(expected)
        return before != wanted && normalized(observed) == wanted
    }

    /// When the full value is unavailable, a newly changed inserted range and its collapsed caret
    /// can confirm the single paste. An identical range that already existed is not evidence.
    static func matchesInsertedRange(original: String, expected: String, location: Int,
                                     inserted: String, observedRange: String?,
                                     caret: Int?, selectionLength: Int?, expectedCaret: Int) -> Bool {
        guard normalized(original) != normalized(expected), !inserted.isEmpty,
              let observedRange, normalized(observedRange) == normalized(inserted),
              caret == expectedCaret, selectionLength == 0,
              location >= 0, location <= original.utf16.count else { return false }
        let beforeRange = NSRange(location: location, length: inserted.utf16.count)
        if let range = Range(beforeRange, in: original), normalized(String(original[range])) == normalized(inserted) {
            return false
        }
        return true
    }
}
