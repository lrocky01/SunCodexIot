import AppKit

private func panelText(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular,
                       secondary: Bool = false) -> NSTextField {
    let view = NSTextField(labelWithString: text)
    view.font = .systemFont(ofSize: size, weight: weight)
    view.textColor = secondary ? .secondaryLabelColor : .labelColor
    view.lineBreakMode = .byTruncatingTail
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
}

private final class PanelSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

private final class QuotaBar: NSView {
    var remaining: UInt8? { didSet { if oldValue != remaining { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.4).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        guard let remaining = remaining, remaining > 0 else { return }
        NSColor.labelColor.setFill()
        let fill = NSRect(x: 0, y: 0, width: bounds.width * CGFloat(remaining) / 100, height: bounds.height)
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

private final class ControlButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false; focusRingType = .default
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func updateTrackingAreas() {
        if let tracking = tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking!); super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(isEnabled ? (isHighlighted ? 0.7 : (hovering ? 0.85 : 1)) : 0.35).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.textBackgroundColor])
        text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (bounds.height - text.size().height) / 2))
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class ControlPanel: NSView {
    var onToggleControl: (() -> Void)?
    var onToggleLogin: (() -> Void)?
    var onOpenLogs: (() -> Void)?
    var onPointerTest: (() -> Void)?
    var onShowHelp: (() -> Void)?
    var onDisclosureChanged: (() -> Void)?

    private let root = NSStackView()
    private let status = panelText("未启用", size: 17, weight: .semibold)
    private let links = panelText("等待手柄连接", secondary: true)
    private let enable = ControlButton(frame: .zero)
    private let sessionTitle = NSTextField(wrappingLabelWithString: "切换到 Codex 聊天后自动同步")
    private let sessionState = panelText("等待同步", secondary: true)
    private let quotaValue = panelText("—", size: 21, weight: .semibold)
    private let quotaBar = QuotaBar()
    private let reset = panelText("等待读取重置时间", secondary: true)
    private let login = NSSwitch()
    private let disclosure = NSButton()
    private let details = NSStackView()
    private let clickTest = NSButton()
    private let footerHint = panelText("启动后需要手动启用控制", size: 11, secondary: true)
    private let version = panelText("", size: 11, secondary: true)
    private var audioLink: Bool?, controlLink: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        root.orientation = .vertical; root.alignment = .leading; root.spacing = 0
        root.setContentHuggingPriority(.required, for: .vertical)
        root.translatesAutoresizingMaskIntoConstraints = false; addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            root.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -20)])

        let brand = NSImageView(image: SunBrand.mark(size: 40))
        brand.setAccessibilityHidden(true); brand.widthAnchor.constraint(equalToConstant: 40).isActive = true
        brand.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let heading = column([panelText(SunBrand.name, size: 21, weight: .semibold),
                              panelText("你的 Codex 无线控制器", secondary: true)], gap: 4)
        add(row([brand, heading], gap: 12), after: 24)

        enable.title = "启用控制"; enable.target = self; enable.action = #selector(toggleControl)
        enable.widthAnchor.constraint(equalToConstant: 96).isActive = true
        enable.heightAnchor.constraint(equalToConstant: 34).isActive = true
        add(row([column([status, links], gap: 4), spacer(), enable]), after: 20)

        let surface = PanelSurface()
        let content = column([], gap: 0)
        content.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: surface.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -16)])
        func item(_ view: NSView, after gap: CGFloat = 0) {
            content.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
            content.setCustomSpacing(gap, after: view)
        }
        item(row([panelText("当前会话", weight: .medium), spacer(), panelText("自动跟随", size: 11, secondary: true)]), after: 8)
        sessionTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        sessionTitle.maximumNumberOfLines = 2; sessionTitle.lineBreakMode = .byWordWrapping
        sessionTitle.cell?.wraps = true; sessionTitle.cell?.isScrollable = false
        sessionTitle.cell?.usesSingleLineMode = false; sessionTitle.preferredMaxLayoutWidth = 400
        sessionTitle.heightAnchor.constraint(equalToConstant: 42).isActive = true
        item(sessionTitle, after: 4); item(sessionState, after: 16)
        item(separator(), after: 12)
        item(row([panelText("本周剩余", weight: .medium), spacer(), quotaValue]), after: 8)
        quotaBar.heightAnchor.constraint(equalToConstant: 4).isActive = true
        quotaBar.setAccessibilityElement(true); quotaBar.setAccessibilityLabel("本周剩余额度")
        item(quotaBar, after: 10); item(reset)
        reset.toolTip = "用量来自本机 CLI 登录账户；重置时间使用北京时间。"
        add(surface, after: 12)

        disclosure.title = "按键与手势"; disclosure.font = .systemFont(ofSize: 12, weight: .medium)
        disclosure.isBordered = false; disclosure.alignment = .left
        disclosure.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        disclosure.imagePosition = .imageLeading; disclosure.contentTintColor = .secondaryLabelColor
        disclosure.target = self; disclosure.action = #selector(toggleDetails)
        disclosure.heightAnchor.constraint(equalToConstant: 28).isActive = true
        add(disclosure, after: 0)
        details.orientation = .vertical; details.alignment = .leading; details.spacing = 10
        for (key, value) in [("A", "长按听写，松开留草稿；单击接受建议或发送"),
                             ("B", "单击最近完成会话 · 双击倾斜 · 长按配对"),
                             ("摇杆", "移动鼠标，中心键单击；倾斜回中停止")] {
            let keyLabel = panelText(key, weight: .semibold)
            keyLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
            let valueLabel = panelText(value, secondary: true)
            let line = row([keyLabel, valueLabel], gap: 8)
            details.addArrangedSubview(line); line.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
        }
        let note = panelText("听写或发送前，先点击 Codex 消息输入框。", size: 11, secondary: true)
        details.addArrangedSubview(note)
        clickTest.title = "中心键点击测试：0"; clickTest.isBordered = false; clickTest.alignment = .left
        clickTest.font = .systemFont(ofSize: 11); clickTest.contentTintColor = .secondaryLabelColor
        clickTest.target = self; clickTest.action = #selector(testPointer)
        details.addArrangedSubview(clickTest)
        add(details, after: 12); details.isHidden = true
        add(separator(), after: 12)

        login.target = self; login.action = #selector(toggleLogin)
        login.setAccessibilityLabel("登录时启动 SunCodexIot")
        let logs = NSButton(title: "日志", target: self, action: #selector(openLogs))
        logs.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        logs.imagePosition = .imageLeading; logs.isBordered = false
        logs.font = .systemFont(ofSize: 12); logs.contentTintColor = .secondaryLabelColor
        logs.toolTip = "打开日志文件夹；日常日志最多 8MB。"
        let help = NSButton(image: NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: "配置与权限说明")!,
                            target: self, action: #selector(showHelp))
        help.isBordered = false; help.contentTintColor = .secondaryLabelColor
        help.toolTip = "配置与权限说明"
        add(row([panelText("登录时启动"), login, spacer(), logs, help], gap: 8), after: 8)
        add(row([footerHint, spacer(), version]))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draw(_ dirtyRect: NSRect) { NSColor.windowBackgroundColor.setFill(); bounds.fill() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    private func column(_ views: [NSView], gap: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = gap
        return stack
    }
    private func row(_ views: [NSView], gap: CGFloat = 12) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = gap
        return stack
    }
    private func spacer() -> NSView {
        let view = NSView(); view.setContentHuggingPriority(.init(1), for: .horizontal)
        return view
    }
    private func separator() -> NSView { let line = NSBox(); line.boxType = .separator; return line }
    private func add(_ view: NSView, after gap: CGFloat = 0) {
        root.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        root.setCustomSpacing(gap, after: view)
    }
    private func set(_ field: NSTextField, _ value: String) { if field.stringValue != value { field.stringValue = value } }

    var preferredHeight: CGFloat { root.fittingSize.height + 40 }

    func updateStatus(_ value: String, armed: Bool) {
        set(status, value)
        let title = armed ? "暂停控制" : "启用控制"
        if enable.title != title { enable.title = title; enable.needsDisplay = true }
    }
    func updateLinks(audio: Bool?, control: Bool?) {
        guard audioLink != audio || controlLink != control else { return }
        audioLink = audio; controlLink = control
        func link(_ value: Bool?, _ name: String) -> String { value.map { name + ($0 ? "已连接" : "未连接") } ?? name + "待确认" }
        set(links, link(audio, "音频") + " · " + link(control, "控制"))
        links.toolTip = "音频使用 HFP，鼠标和按键使用 BLE。"
    }
    func updateTelemetry(title: String, state: String, remaining: UInt8?, resetTime: String) {
        set(sessionTitle, title.isEmpty ? "切换到 Codex 聊天后自动同步" : title)
        sessionTitle.toolTip = title
        set(sessionState, state)
        set(quotaValue, remaining.map { "\($0)%" } ?? "—")
        quotaBar.remaining = remaining
        quotaBar.setAccessibilityValue(remaining.map { "剩余\($0)%" } ?? "用量未知")
        set(reset, resetTime.isEmpty ? "等待读取重置时间" : "\(resetTime) 重置 · 北京时间")
    }
    func updateMaintenance(enabled: Bool, pending: Bool, version value: String, logStatus: String) {
        login.state = pending ? .mixed : (enabled ? .on : .off)
        login.toolTip = pending ? "在系统设置中确认登录启动" : "登录后启动应用；手柄控制仍需手动启用。"
        set(version, "v\(value)"); version.toolTip = logStatus
    }
    func updateClickCount(_ count: Int) { clickTest.title = "中心键点击测试：\(count)" }

    @objc private func toggleControl() { onToggleControl?() }
    @objc private func toggleLogin() { onToggleLogin?() }
    @objc private func openLogs() { onOpenLogs?() }
    @objc private func testPointer() { onPointerTest?() }
    @objc private func showHelp() { onShowHelp?() }
    @objc private func toggleDetails() {
        details.isHidden.toggle()
        disclosure.image = NSImage(systemSymbolName: details.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        disclosure.setAccessibilityValue(details.isHidden ? "已收起" : "已展开")
        onDisclosureChanged?()
    }
}
