import AppKit
import Foundation

@main
enum InputReadbackRegression {
    static func main() {
        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            if condition() { print("PASS \(label)") }
            else { print("FAIL \(label)"); failures += 1 }
        }

        check(InsertionReadback.matchesWholeValue(original: "原文", expected: "原文你好", observed: "原文你好"),
              "confirm changed whole text without requiring a caret")
        check(!InsertionReadback.matchesWholeValue(original: "原文", expected: "原文你好", observed: "原文"),
              "unchanged input is never confirmed")
        check(InsertionReadback.matchesWholeValue(original: "行一\r\n", expected: "行一\r\n你好", observed: "行一\n你好"),
              "accept equivalent line endings")
        check(!InsertionReadback.matchesWholeValue(original: "行一\r\n", expected: "行一\n", observed: "行一\n"),
              "line-ending conversion alone is not evidence of insertion")
        check(!InsertionReadback.matchesWholeValue(original: "原文", expected: "原文你好", observed: "原文你好之外"),
              "unrelated changed text is not confirmed")

        func range(_ observed: String?, _ caret: Int?, _ length: Int?, original: String = "甲乙") -> Bool {
            InsertionReadback.matchesInsertedRange(original: original, expected: "甲新乙", location: 1,
                                                   inserted: "新", observedRange: observed,
                                                   caret: caret, selectionLength: length, expectedCaret: 2)
        }
        check(range("新", 2, 0), "confirm newly inserted range with collapsed caret")
        check(!range("旧", 2, 0) && !range("新", nil, 0) && !range("新", 2, 1),
              "reject unmatching range or unconfirmed selection")
        check(!range("新", 2, 0, original: "甲新丙"), "pre-existing matching text is not proof of paste")

        let board = NSPasteboard(name: NSPasteboard.Name("com.speakorally.readback-test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let tokenType = NSPasteboard.PasteboardType("com.speakorally.paste-transaction")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let extra = NSPasteboard.PasteboardType("com.speakorally.synthetic-compatible-format")
        func installItem(sensitive: Bool) -> Bool {
            board.clearContents()
            let item = NSPasteboardItem()
            guard item.setString("prior dictation", forType: .string),
                  item.setString(UUID().uuidString, forType: tokenType),
                  item.setData(Data(), forType: transient),
                  item.setData(Data([1, 2]), forType: extra) else { return false }
            if sensitive && !item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) { return false }
            return board.writeObjects([item]) && PasteboardTransaction.markOwnedForTesting(board)
        }
        check(installItem(sensitive: false), "prepare owned clipboard with an additional safe format")
        if case .success(let transaction) = PasteboardTransaction.begin(board, text: "next dictation") {
            check(transaction.restoreIfOwned() == .restored && board.string(forType: .string) == "prior dictation" &&
                  board.pasteboardItems?.first?.data(forType: extra) == Data([1, 2]),
                  "restore the owned clipboard and its additional format")
        } else { check(false, "restore the owned clipboard and its additional format") }
        check(installItem(sensitive: true), "prepare protected clipboard")
        if case .failure = PasteboardTransaction.begin(board, text: "next dictation") {
            check(board.string(forType: .string) == "prior dictation", "protected clipboard is not overwritten")
        } else { check(false, "protected clipboard is not overwritten") }
        if failures != 0 { exit(1) }
    }
}
