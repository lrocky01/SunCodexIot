import AppKit
import ApplicationServices

struct ComposerTarget {
    let pid: pid_t
    let window: AXUIElement
    let input: AXUIElement
    let title: String
}
final class NativeHold {
    private(set) var down = false
    private var target: ComposerTarget?
    // Dictation uses only this fixed shortcut. Physical A-click submission is
    // separately guarded in NativeSend; releasing a long hold never submits.
    static let keycode: CGKeyCode = 2
    static let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
    static func bindingConfigured() -> Bool {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/keybindings.json")
        guard let data = try? Data(contentsOf: path),
              let values = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
        let matches = values.filter { $0["command"] as? String == "globalDictationHold" }
        guard matches.count == 1, let key = matches[0]["key"] as? String else { return false }
        func normalized(_ key: String) -> Set<String> {
            Set(key.lowercased().split(separator: "+").map {
                let part = $0.trimmingCharacters(in: .whitespaces)
                return part == "control" ? "ctrl" : (part == "option" ? "alt" : part)
            })
        }
        let parts = normalized(key)
        let accepted: Set<Set<String>> = [["control","alt","shift","d"], ["ctrl","alt","shift","d"], ["control","option","shift","d"]]
        guard accepted.contains(parts) else { return false }
        // This chord must not also invoke the toggle or any submit command.
        return !values.contains { row in
            guard row["command"] as? String != "globalDictationHold", let k = row["key"] as? String else { return false }
            return normalized(k) == parts
        }
    }
    static func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value
    }
    static func composerTarget() -> ComposerTarget? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.openai.codex" else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let focused = attribute(ax, kAXFocusedUIElementAttribute as CFString),
              CFGetTypeID(focused) == AXUIElementGetTypeID(),
              let window = attribute(ax, kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let input = unsafeBitCast(focused, to: AXUIElement.self)
        // A short single-line field (search, settings, terminal) is not a composer target.
        guard attribute(input, kAXRoleAttribute as CFString) as? String == (kAXTextAreaRole as String) else { return nil }
        let labels = [kAXDescriptionAttribute as String, kAXHelpAttribute as String,
                      kAXIdentifierAttribute as String, "AXPlaceholderValue", "AXDOMIdentifier"]
            .compactMap { attribute(input, $0 as CFString) as? String }.joined(separator: " ").lowercased()
        guard !["terminal", "终端", "comment", "评论", "annotation"].contains(where: labels.contains),
              ["composer", "prompt", "codex", "message", "提问", "消息", "询问"].contains(where: labels.contains) else { return nil }
        let win = unsafeBitCast(window, to: AXUIElement.self)
        return ComposerTarget(pid: app.processIdentifier, window: win, input: input,
                              title: attribute(win, kAXTitleAttribute as CFString) as? String ?? "")
    }
    func targetMismatch() -> String? {
        guard let t = target else { return "听写目标已清除" }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == t.pid else { return "前台应用已切换" }
        guard let win = Self.attribute(AXUIElementCreateApplication(t.pid), kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(win) == AXUIElementGetTypeID() else { return "无法确认原窗口" }
        guard CFEqual(t.window, win) else { return "前台窗口已切换" }
        guard (Self.attribute(t.window, kAXTitleAttribute as CFString) as? String ?? "") == t.title else { return "窗口标题已变化" }
        return nil
    }
    func press(_ t: ComposerTarget) -> Bool {
        guard !down, Self.bindingConfigured(), CGPreflightPostEventAccess(), AXIsProcessTrusted() else { return false }
        let source = CGEventSource(stateID: .privateState)
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: Self.keycode, keyDown: true) else { return false }
        target = t; down = true; event.flags = Self.flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.post(tap: .cghidEventTap)
        return true
    }
    func release() {
        guard down else { return }
        if let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: Self.keycode, keyDown: false) {
            event.flags = Self.flags; event.post(tap: .cghidEventTap)
        }
        down = false; target = nil
    }
}
