import AppKit
import ApplicationServices

enum DesktopTarget {
    enum Selection { case unavailable, unresolved, chat(SelectedChat) }
    static func selection() -> Selection {
        guard AXIsProcessTrusted(),let app=NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier=="com.openai.codex" else { return .unavailable }
        let root=AXUIElementCreateApplication(app.processIdentifier)
        guard let raw=NativeHold.attribute(root,kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(raw)==AXUIElementGetTypeID() else { return .unresolved }
        let window=unsafeBitCast(raw,to:AXUIElement.self)
        guard let title=NativeHold.attribute(window,kAXTitleAttribute as CFString) as? String,
              let chat=ChatTitleCatalog.resolve(title),
              let current=NativeHold.attribute(root,kAXFocusedWindowAttribute as CFString),CFEqual(raw,current),
              NativeHold.attribute(window,kAXTitleAttribute as CFString) as? String==title else { return .unresolved }
        return .chat(chat)
    }
    static func frontmost() -> UUID? {
        if case .chat(let chat)=selection() { return chat.id }
        return nil
    }
    static func executable() -> URL? {
        guard let app=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex") else { return nil }
        let path=app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        return FileManager.default.isExecutableFile(atPath:path.path) ? path : nil
    }
}
