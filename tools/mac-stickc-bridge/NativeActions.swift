import AppKit
import ApplicationServices

enum NativePointer {
    static func move(dx: Double, dy: Double) {
        guard CGPreflightPostEventAccess(), dx.isFinite, dy.isFinite, abs(dx)+abs(dy)>0.01,
              let position = CGEvent(source: nil)?.location else { return }
        var count: UInt32 = 0, displays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displays, &count) == .success, count > 0 else { return }
        let proposed = CGPoint(x: position.x+dx, y: position.y+dy)
        var destination = proposed
        let bounds = displays.prefix(Int(count)).map { CGDisplayBounds($0) }
        if !bounds.contains(where: { $0.contains(proposed) }) {
            destination = bounds.map { r in CGPoint(x: min(max(proposed.x,r.minX),r.maxX-1), y: min(max(proposed.y,r.minY),r.maxY-1)) }
                .min { hypot($0.x-proposed.x,$0.y-proposed.y) < hypot($1.x-proposed.x,$1.y-proposed.y) } ?? position
        }
        CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: .mouseMoved,
            mouseCursorPosition: destination, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    static func click() -> Bool {
        guard CGPreflightPostEventAccess(), let point = CGEvent(source: nil)?.location else { return false }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else { return false }
        down.setIntegerValueField(.mouseEventClickState, value: 1); up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap); return true
    }
}
enum NativeSend {
    static func hasDraft(_ target: ComposerTarget) -> Bool? {
        guard let value = NativeHold.attribute(target.input,kAXValueAttribute as CFString) as? String else { return nil }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private static func matches(_ expected: ComposerTarget) -> Bool {
        guard let current = NativeHold.composerTarget() else { return false }
        return current.pid == expected.pid && current.title == expected.title &&
            CFEqual(current.window,expected.window) && CFEqual(current.input,expected.input)
    }
    private static func sameFrontWindow(_ expected: ComposerTarget) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expected.pid,
              let window = NativeHold.attribute(AXUIElementCreateApplication(expected.pid),kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(window) == AXUIElementGetTypeID(), CFEqual(window,expected.window) else { return false }
        return NativeHold.attribute(expected.window,kAXTitleAttribute as CFString) as? String == expected.title
    }
    static func perform(expected: ComposerTarget, draftAtPress: Bool?, allowed: @escaping () -> Bool,
                        completion: @escaping (String) -> Void) {
        guard allowed(), AXIsProcessTrusted(), matches(expected) else {
            completion("A操作已取消：输入目标变化"); return
        }
        switch ComposerClickPolicy.action(draftAtPress:draftAtPress,draftNow:hasDraft(expected)) {
        case .sendDraft: completion(sendDraft(expected:expected))
        case .retry: completion("草稿状态变化，请再点A")
        case .unavailable: completion("无法读取当前草稿")
        case .acceptPrediction:
            // Codex's prediction decoration is inert and aria-hidden. Use its native
            // Tab acceptance, then verify a real AXValue; never submit in this branch.
            let modifiers = CGEventSource.flagsState(.combinedSessionState)
            guard CGPreflightPostEventAccess(), modifiers.intersection([.maskShift,.maskControl,.maskAlternate,.maskCommand]).isEmpty,
                  let down = CGEvent(keyboardEventSource:CGEventSource(stateID:.privateState),virtualKey:48,keyDown:true),
                  let up = CGEvent(keyboardEventSource:CGEventSource(stateID:.privateState),virtualKey:48,keyDown:false),
                  allowed(), matches(expected), hasDraft(expected) == false else {
                completion("接受建议已取消，请松开修饰键并重试"); return
            }
            down.flags=[]; up.flags=[]
            down.setIntegerValueField(.keyboardEventAutorepeat,value:0)
            down.postToPid(expected.pid); up.postToPid(expected.pid)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) {
                guard allowed(), sameFrontWindow(expected) else {
                    completion("接受建议已取消：窗口或状态变化"); return
                }
                if matches(expected), hasDraft(expected) == true {
                    completion("建议已转为草稿，再点A发送")
                } else {
                    // With no prediction, ordinary Tab may advance focus. Restore
                    // only the original composer in the unchanged foreground window.
                    if hasDraft(expected) == false {
                        _ = AXUIElementSetAttributeValue(expected.input,kAXFocusedAttribute as CFString,kCFBooleanTrue)
                    }
                    completion("没有可接受的建议，请输入或长按A听写")
                }
            }
        }
    }
    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        (NativeHold.attribute(node,kAXChildrenAttribute as CFString) as? [AXUIElement]) ?? []
    }
    private static func sendDraft(expected: ComposerTarget) -> String {
        guard AXIsProcessTrusted(), let current = NativeHold.composerTarget(), current.pid == expected.pid,
              CFEqual(current.window,expected.window), CFEqual(current.input,expected.input), current.title == expected.title else { return "发送已取消：输入目标变化" }
        guard let value = NativeHold.attribute(current.input,kAXValueAttribute as CFString) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "没有可发送的文字" }
        var ancestor = current.input
        for _ in 0..<5 {
            guard let parent = NativeHold.attribute(ancestor,kAXParentAttribute as CFString), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            ancestor = unsafeBitCast(parent,to: AXUIElement.self)
            let role=NativeHold.attribute(ancestor,kAXRoleAttribute as CFString) as? String
            if role == "AXWebArea" || role == (kAXWindowRole as String) { break }
            var queue = children(ancestor), candidates = [AXUIElement](), inspected = 0
            while !queue.isEmpty && inspected < 180 {
                let node = queue.removeFirst(); inspected += 1
                if NativeHold.attribute(node,kAXRoleAttribute as CFString) as? String == (kAXButtonRole as String) {
                    let labels = [kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute,kAXIdentifierAttribute]
                        .compactMap { NativeHold.attribute(node,$0 as CFString) as? String }.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                    let matches = labels.contains { text in
                        ["send","send message","send prompt","发送","发送消息","发送提示","queue message","加入队列"].contains(text) || text.hasPrefix("send message (") || text.hasPrefix("send prompt (") || text.hasPrefix("发送消息（") || text.hasPrefix("发送提示（") || text == "composer-submit-button"
                    }
                    if matches && (NativeHold.attribute(node,kAXEnabledAttribute as CFString) as? Bool == true) { candidates.append(node) }
                }
                // Inspect structure and button metadata, never collect chat text.
                if NativeHold.attribute(node,kAXRoleAttribute as CFString) as? String != (kAXTextAreaRole as String) { queue.append(contentsOf: children(node)) }
            }
            if candidates.count > 1 { return "发送已取消：按钮不唯一" }
            if let button = candidates.first {
                guard let verify = NativeHold.composerTarget(), verify.pid==expected.pid, verify.title==expected.title,
                      CFEqual(verify.input,expected.input), CFEqual(verify.window,expected.window) else { return "发送已取消：焦点变化" }
                return AXUIElementPerformAction(button,kAXPressAction as CFString) == .success ? "已发送" : "发送按钮未响应"
            }
        }
        return "未找到当前草稿的发送按钮"
    }
}
