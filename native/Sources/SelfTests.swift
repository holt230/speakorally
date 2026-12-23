import AppKit
import Carbon
import Foundation
import LocalAuthentication
import Security

enum SelfTests {
    static func run() -> Bool {
        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            if condition() { print("PASS \(label)") }
            else { print("FAIL \(label)"); failures += 1 }
        }
        func event(_ value: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
        }

        do {
            let modelList = try ModelCatalogProtocol.parse(event(["data": [["id": "custom-b"], ["id": "custom-a"], ["id": "custom-a"], ["id": "bad\nmodel"], ["id": ""]]]))
            check(modelList == ["custom-a", "custom-b"], "model catalog deduplicates and rejects control characters")
            check((try? ModelCatalogProtocol.parse(event(["data": []]))) == nil, "empty model catalog is a visible error")
            check((try? ModelCatalogProtocol.parse(event(["models": ["custom-a"]]))) == nil, "unsupported model catalog format requires manual model input")
            let endpoint = try Endpoint("https://example.com/v1/")
            check(endpoint.clientSecretURL.absoluteString == "https://example.com/v1/realtime/client_secrets", "client secret URL")
            let websocketURL = try endpoint.websocketURL(model: "model name")
            check(websocketURL.absoluteString == "wss://example.com/v1/realtime?model=model%20name", "websocket URL and query encoding")
            check((try? Endpoint("http://127.0.0.1:8317/v1")) != nil, "local HTTP accepted")
            check((try? Endpoint("http://example.com/v1")) == nil, "remote HTTP rejected")
            check((try? Endpoint("https://name:password@example.com/v1")) == nil, "URL credentials rejected")
            check((try? Endpoint("https://example.com/v1?token=x")) == nil, "URL query rejected")

            let body = RealtimeProtocol.secretBody(model: "test-model")
            let session = body["session"] as? [String: Any]
            let audio = session?["audio"] as? [String: Any]
            let input = audio?["input"] as? [String: Any]
            let format = input?["format"] as? [String: Any]
            check(session?["output_modalities"] as? [String] == ["text"], "text output requested")
            check(input?["turn_detection"] is NSNull, "manual turn detection")
            check(format?["rate"] as? Int == 24_000 && format?["type"] as? String == "audio/pcm", "PCM format")
            check(RealtimeProtocol.appendEvent(Data([1, 2]))["audio"] as? String == "AQI=", "audio base64")

            var accumulator = RealtimeAccumulator()
            _ = try accumulator.consume(event(["type": "response.output_text.delta", "delta": "你好"]))
            _ = try accumulator.consume(event(["type": "response.output_text.delta", "delta": "世界"]))
            let result = try accumulator.consume(event(["type": "response.done", "response": ["status": "completed"]]))
            check(result == "你好世界", "text deltas and completion")
            var failed = RealtimeAccumulator()
            _ = try failed.consume(event(["type": "response.output_text.delta", "delta": "partial"]))
            do {
                _ = try failed.consume(event(["type": "response.done", "response": ["status": "failed"]]))
                check(false, "failed response rejected")
            } catch { check(true, "failed response rejected") }
            var fallback = RealtimeAccumulator()
            let final = try fallback.consume(event(["type": "response.done", "response": ["status": "completed", "output": [["content": [["type": "output_text", "text": "结果"]]]]]]))
            check(final == "结果", "completed response fallback")

            let cleanupConfiguration = try TextCleanupConfiguration(baseURL: "https://example.com/v1", model: "test-model",
                                                                      prompt: "my custom cleanup prompt", api: .chatCompletions)
            let deepBody = TextCleanupProtocol.body(text: "原话", configuration: cleanupConfiguration)
            let messages = deepBody["messages"] as? [[String: String]]
            check(deepBody["model"] as? String == "test-model" && messages?.last?["content"] == "原话" &&
                  messages?.first?["content"] == "my custom cleanup prompt" && deepBody["thinking"] == nil,
                  "custom model and prompt use provider-neutral Chat Completions request")
            let rewrite = try TextCleanupProtocol.parse(event(["choices": [["finish_reason": "stop", "message": ["content": " 整理结果 "]]]]), api: .chatCompletions)
            check(rewrite == "整理结果", "Chat Completions cleanup response")
            do {
                _ = try TextCleanupProtocol.parse(event(["choices": [["finish_reason": "length", "message": ["content": "不完整"]]]]), api: .chatCompletions)
                check(false, "truncated cleanup response rejected")
            } catch { check(true, "truncated cleanup response rejected") }
            let responsesConfiguration = try TextCleanupConfiguration(baseURL: "https://example.com/v1", model: "another-model",
                                                                        prompt: "a different custom prompt", api: .responses)
            let responsesBody = TextCleanupProtocol.body(text: "原话", configuration: responsesConfiguration)
            check(responsesConfiguration.requestURL.absoluteString == "https://example.com/v1/responses" &&
                  responsesBody["instructions"] as? String == "a different custom prompt" &&
                  responsesBody["store"] as? Bool == false, "custom prompt and endpoint use Responses without storage")
            let responsesText = try TextCleanupProtocol.parse(event(["status": "completed", "output": [
                ["type": "message", "role": "assistant", "phase": "commentary", "content": [["type": "output_text", "text": "working"]]],
                ["type": "message", "role": "assistant", "phase": "final_answer", "content": [["type": "output_text", "text": "最终整理结果"]]]
            ]]), api: .responses)
            check(responsesText == "最终整理结果", "Responses parser selects final text and excludes commentary")
            let preferenceSuite = "com.speakorally.configuration-test.\(UUID().uuidString)"
            let isolatedDefaults = UserDefaults(suiteName: preferenceSuite)!
            defer { isolatedDefaults.removePersistentDomain(forName: preferenceSuite) }
            let fresh = TextCleanupConfiguration.savedFields(isolatedDefaults)
            check(fresh.baseURL.isEmpty && fresh.model.isEmpty, "new cleanup configuration does not select a fixed provider or model")
            isolatedDefaults.set("https://service.example/v1", forKey: "speakorally.cleanupBaseURL")
            isolatedDefaults.set("my-model", forKey: "speakorally.cleanupModel")
            isolatedDefaults.set("my own editing rules", forKey: "speakorally.cleanupPrompt")
            isolatedDefaults.set(TextAPIKind.responses.rawValue, forKey: "speakorally.cleanupAPI")
            let restoredCleanup = try TextCleanupConfiguration.saved(isolatedDefaults)
            check(restoredCleanup.model == "my-model" && restoredCleanup.prompt == "my own editing rules" &&
                  restoredCleanup.api == .responses && restoredCleanup.requestURL.absoluteString == "https://service.example/v1/responses",
                  "custom address, model, API and prompt survive saved configuration reload")

            let insertion = TextTargetSnapshot(value: "你好 world!", location: 3, length: 5).replacing(with: "随言")
            check(insertion?.value == "你好 随言!" && insertion?.caret == 5, "replace selection preserves surrounding text")
            let unicode = TextTargetSnapshot(value: "A😀B", location: 3, length: 0).replacing(with: "好")
            check(unicode?.value == "A😀好B" && unicode?.caret == 4, "UTF-16 caret handling")
            check(TextTargetSnapshot(value: "A😀B", location: 2, length: 0).replacing(with: "x") == nil, "reject split UTF-16 character")
            check(TextTargetSnapshot(value: "A😀B", location: 1, length: 1).replacing(with: "x") == nil, "reject selection ending inside UTF-16 character")
            check(TextTargetSnapshot(value: "abc", location: 4, length: 0).replacing(with: "x") == nil, "reject invalid selection")
            var ticket = InsertionTicket()
            check(ticket.consume() && !ticket.consume(), "at most one insertion attempt")
            let initial = TextTargetSnapshot(value: "草稿", location: 2, length: 0)
            func safe(_ current: TextTargetSnapshot, sameWindow: Bool = true, sameElement: Bool = true,
                      applicationChanged: Bool = false, secure: Bool = false) -> Bool {
                InsertionSafety.permits(original: initial, current: current, sameProcess: true,
                                        sameWindow: sameWindow, sameElement: sameElement, sameRole: true,
                                        applicationChanged: applicationChanged, secure: secure)
            }
            check(safe(initial), "unchanged target accepted")
            check(!safe(TextTargetSnapshot(value: "新草稿", location: 2, length: 0)), "changed text rejected")
            check(!safe(TextTargetSnapshot(value: "草稿", location: 1, length: 0)), "changed selection rejected")
            check(!safe(initial, sameWindow: false) && !safe(initial, sameElement: false), "changed focus rejected")
            check(!safe(initial, applicationChanged: true), "application switch rejected")
            check(!safe(initial, secure: true), "secure input rejected")
            let unchanged = TextTargetSnapshot(value: "原话", location: 0, length: 2).replacing(with: "原话")
            check(unchanged != nil && !InsertionSafety.changesValue(original: "原话", expected: unchanged!.value),
                  "identical replacement does not trigger paste")
            check(InsertionSafety.changesValue(original: "原话", expected: "新话"), "changed replacement requires paste")

            let keyStatusQuery = KeychainItemProbe.request([kSecClass as String: kSecClassGenericPassword])
            check(keyStatusQuery[kSecReturnData as String] == nil &&
                  keyStatusQuery[kSecReturnAttributes as String] as? Bool == true &&
                  (keyStatusQuery[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true,
                  "keychain status probe requests attributes without secret data or UI")

            // Exercise every combination of permission states without requesting system access.
            var permissionGateCases = 0
            var permissionGateValid = true
            for microphone in PermissionAccess.allCases {
                for speech in PermissionAccess.allCases {
                    for accessibility in PermissionAccess.allCases {
                        for inputMonitoring in PermissionAccess.allCases {
                            let snapshot = PermissionSnapshot(microphone: microphone, speechRecognition: speech,
                                                              accessibility: accessibility, inputMonitoring: inputMonitoring)
                            for usesSystemSpeech in [false, true] {
                                for usesSingleModifier in [false, true] {
                                    let requirements = PermissionRequirements(usesSystemSpeech: usesSystemSpeech,
                                                                             usesSingleModifier: usesSingleModifier)
                                    let allowed = microphone == .granted && accessibility == .granted &&
                                        (!usesSystemSpeech || speech == .granted) &&
                                        (!usesSingleModifier || inputMonitoring == .granted)
                                    for completed in [false, true] {
                                        permissionGateCases += 1
                                        let actual = PermissionGatePolicy.canEnter(completedSetup: completed,
                                                                                  snapshot: snapshot, requirements: requirements)
                                        permissionGateValid = permissionGateValid && actual == (completed && allowed)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            check(permissionGateCases == 2048 && permissionGateValid,
                  "permission gate rejects missing, denied, restricted and unconfirmed access across 2048 cases")
            let allPermissions = PermissionSnapshot(microphone: .granted, speechRecognition: .granted,
                                                     accessibility: .granted, inputMonitoring: .granted)
            let singleKeyRequirements = PermissionRequirements(usesSystemSpeech: true, usesSingleModifier: true)
            var revokedPermission = allPermissions
            revokedPermission.accessibility = .denied
            check(PermissionGatePolicy.canEnter(completedSetup: true, snapshot: allPermissions, requirements: singleKeyRequirements) &&
                  !PermissionGatePolicy.canEnter(completedSetup: true, snapshot: revokedPermission, requirements: singleKeyRequirements),
                  "revoked permission relocks an already completed setup")
            check(PermissionRequirements(usesSystemSpeech: false, usesSingleModifier: false).required == [.microphone, .accessibility],
                  "CPA with a combination key does not require unused speech or input monitoring access")

            let silence: [Int16] = [0, 0, 0, 0]
            let quiet: [Int16] = [320, -320, 320, -320]
            let loud: [Int16] = [16000, -16000, 16000, -16000]
            let silenceLevel = silence.withUnsafeBufferPointer { AudioLevelMeter.normalized($0) }
            let quietLevel = quiet.withUnsafeBufferPointer { AudioLevelMeter.normalized($0) }
            let loudLevel = loud.withUnsafeBufferPointer { AudioLevelMeter.normalized($0) }
            check(silenceLevel == 0 && quietLevel > silenceLevel && loudLevel > quietLevel && loudLevel <= 1,
                  "audio meter follows synthetic signal level")

            check(DictationShortcut.legacy("controlOptionSpace") == .controlOptionSpace, "restore legacy shortcut")
            let customShortcut = DictationShortcut(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey), keyName: "R")
            let encodedShortcut = try JSONEncoder().encode(customShortcut)
            let decodedShortcut = try JSONDecoder().decode(DictationShortcut.self, from: encodedShortcut)
            check(decodedShortcut == customShortcut, "persist custom shortcut")
            check(customShortcut.isValid && customShortcut.label == "⌃ ⌥ R", "custom shortcut label and validation")
            let fn = DictationShortcut.singleModifier(UInt16(kVK_Function))
            check(fn?.isValid == true && fn?.isSingleModifier == true && fn?.label == "Fn", "allow standalone Fn")
            check(DictationShortcut.singleModifier(UInt16(kVK_RightOption))?.isValid == true, "allow standalone right Option")
            check(DictationShortcut(keyCode: UInt32(kVK_F11), modifiers: 0, keyName: "F11").isValid,
                  "allow standalone function key")
            check(!DictationShortcut(keyCode: UInt32(kVK_ANSI_R), modifiers: 0, keyName: "R").isValid,
                  "do not hijack ordinary single-letter typing")
            var tap = SingleModifierTracker(keyCode: UInt16(kVK_Function))
            check(!tap.flagsChanged(keyCode: UInt16(kVK_Function), flags: .function) &&
                  tap.flagsChanged(keyCode: UInt16(kVK_Function), flags: []), "standalone modifier fires on release")
            var chord = SingleModifierTracker(keyCode: UInt16(kVK_Function))
            _ = chord.flagsChanged(keyCode: UInt16(kVK_Function), flags: .function)
            chord.noteKeyDown()
            check(!chord.flagsChanged(keyCode: UInt16(kVK_Function), flags: []), "modifier used with another key does not fire")
            var chordFlags = SingleModifierTracker(keyCode: UInt16(kVK_Function))
            _ = chordFlags.flagsChanged(keyCode: UInt16(kVK_Function), flags: .function)
            _ = chordFlags.flagsChanged(keyCode: UInt16(kVK_Option), flags: [.function, .option])
            check(!chordFlags.flagsChanged(keyCode: UInt16(kVK_Function), flags: .option),
                  "modifier used with another modifier does not fire")
            check(!DictationShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey), keyName: "V").isValid,
                  "reject globally intercepting plain Command shortcut")
            check(!DictationShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey), keyName: "4").isValid,
                  "protect macOS screenshot shortcut")
            check(!DictationShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(cmdKey | controlKey), keyName: "Q").isValid,
                  "protect macOS lock shortcut")
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option],
                                          timestamp: 0, windowNumber: 0, context: nil, characters: "r",
                                          charactersIgnoringModifiers: "r", isARepeat: false, keyCode: UInt16(kVK_ANSI_R)) {
                if case .success(let captured) = DictationShortcut.capture(key) {
                    check(captured == customShortcut, "capture custom keyboard combination")
                } else { check(false, "capture custom keyboard combination") }
            } else { check(false, "create synthetic keyboard event") }
            check(AppState.SystemFeedback.inserted.dismissDelay == 0, "hide panel immediately after confirmed insertion")
            check(AppState.SystemFeedback.uncertain.dismissDelay == 4_000_000_000 &&
                  AppState.SystemFeedback.retained.dismissDelay == 4_000_000_000,
                  "dismiss retained and uncertain notifications")
            check(AppState.SystemFeedback.clipboardNotice.dismissDelay == 6_000_000_000,
                  "dismiss clipboard warning after a short notice")

            // A unique named pasteboard keeps these tests away from the user's clipboard.
            let board = NSPasteboard(name: NSPasteboard.Name("com.speakorally.selftest.\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            board.clearContents()
            let originalItem = NSPasteboardItem()
            let nextItem = NSPasteboardItem()
            _ = originalItem.setString("original", forType: .string)
            _ = originalItem.setString("<p>original</p>", forType: .html)
            _ = nextItem.setString("second", forType: .string)
            check(board.writeObjects([originalItem, nextItem]), "prepare isolated pasteboard")
            switch PasteboardTransaction.begin(board, text: "synthetic dictation") {
            case .failure: check(false, "start clipboard transaction")
            case .success(let transaction):
                check(board.string(forType: .string) == "synthetic dictation", "temporary clipboard text")
                check(transaction.restoreIfOwned() == .restored, "restore original pasteboard")
                let restored = board.pasteboardItems ?? []
                check(restored.count == 2 && restored[0].string(forType: .string) == "original" &&
                      restored[0].string(forType: .html) == "<p>original</p>" &&
                      restored[1].string(forType: .string) == "second", "restore multiple items and formats")
            }
            switch PasteboardTransaction.begin(board, text: "synthetic dictation") {
            case .failure: check(false, "start clipboard conflict test")
            case .success(let transaction):
                board.clearContents()
                _ = board.setString("newer user copy", forType: .string)
                check(transaction.restoreIfOwned() == .changed && board.string(forType: .string) == "newer user copy",
                      "do not overwrite newer clipboard")
            }
            board.clearContents()
            let secretItem = NSPasteboardItem()
            _ = secretItem.setString("synthetic secret", forType: .string)
            _ = secretItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            _ = board.writeObjects([secretItem])
            if case .failure = PasteboardTransaction.begin(board, text: "synthetic dictation") {
                check(board.string(forType: .string) == "synthetic secret", "reject concealed clipboard without changes")
            } else {
                check(false, "reject concealed clipboard without changes")
            }
            board.clearContents()
            _ = board.setString("initial synthetic clipboard", forType: .string)
            if case .success = PasteboardTransaction.begin(board, text: "first unconfirmed dictation") {
                if case .success(let second) = PasteboardTransaction.begin(board, text: "second dictation") {
                    check(board.string(forType: .string) == "second dictation", "next dictation can replace an owned unconfirmed temporary clipboard")
                    check(second.restoreIfOwned() == .restored && board.string(forType: .string) == "first unconfirmed dictation",
                          "restore prior temporary clipboard without losing its ownership")
                    if case .success(let third) = PasteboardTransaction.begin(board, text: "third dictation") {
                        check(third.restoreIfOwned() == .restored, "repeated dictation remains usable after restoring an owned clipboard")
                    } else { check(false, "repeated dictation remains usable after restoring an owned clipboard") }
                } else { check(false, "next dictation can replace an owned unconfirmed temporary clipboard") }
            } else { check(false, "prepare repeated dictation regression") }
            board.clearContents()
            let externalTransient = NSPasteboardItem()
            _ = externalTransient.setString("external synthetic transient", forType: .string)
            _ = externalTransient.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            _ = externalTransient.setString(UUID().uuidString, forType: NSPasteboard.PasteboardType("com.speakorally.paste-transaction"))
            _ = board.writeObjects([externalTransient])
            if case .failure = PasteboardTransaction.begin(board, text: "synthetic dictation") {
                check(true, "do not trust foreign transient clipboards that imitate a dictation marker")
            } else { check(false, "do not trust foreign transient clipboards that imitate a dictation marker") }
            board.clearContents()
            switch PasteboardTransaction.begin(board, text: "synthetic dictation") {
            case .failure: check(false, "start empty clipboard transaction")
            case .success(let transaction):
                check(transaction.restoreIfOwned() == .restored && (board.pasteboardItems ?? []).isEmpty,
                      "restore empty clipboard")
            }
        } catch {
            print("FAIL unexpected error: \(error.localizedDescription)")
            failures += 1
        }
        print(failures == 0 ? "All self-tests passed." : "\(failures) self-test(s) failed.")
        return failures == 0
    }
}
