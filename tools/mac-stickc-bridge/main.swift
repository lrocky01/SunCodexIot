import AppKit
import CoreBluetooth
import CoreAudio
import IOBluetooth
import Darwin
setbuf(stdout, nil)

@available(macOS 14.2, *)
final class Bridge: NSObject, NSApplicationDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    let serviceID = CBUUID(string: "4c430001-7a83-4ab1-b0ef-c073c7587701")
    let statusID = CBUUID(string: "4c430002-7a83-4ab1-b0ef-c073c7587701")
    let controlID = CBUUID(string: "4c430003-7a83-4ab1-b0ef-c073c7587701")
    let pttID = CBUUID(string: "4c430004-7a83-4ab1-b0ef-c073c7587701")
    let inputID = CBUUID(string: "4c430005-7a83-4ab1-b0ef-c073c7587701")
    let observe = CommandLine.arguments.contains("--observe")
    // Read device identity from local preferences, never from published constants.
    let expectedID = UUID(uuidString: UserDefaults(suiteName:"local.suncodexiot.stickc-bridge")?.string(forKey:"controllerPeripheralID") ?? "") ?? UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
    let controllerAddress = UserDefaults(suiteName:"local.suncodexiot.stickc-bridge")?.string(forKey:"controllerBluetoothAddress") ?? ""
    var deviceBindingConfigured: Bool {
        expectedID != UUID(uuidString:"00000000-0000-0000-0000-000000000000")! &&
        controllerAddress != "00:00:00:00:00:00" &&
        controllerAddress.range(of:"^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$",options:.regularExpression) != nil
    }
    let hold = NativeHold()
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var control: CBCharacteristic?, status: CBCharacteristic?, ptt: CBCharacteristic?, input: CBCharacteristic?
    var gate = PTTGate()
    var writes = ControlWrites()
    var writeStarted = Date.distantPast
    var latestFrame: PTTFrame?
    var readySent = false, readyAccepted = false
    var leaseAcks = 0
    var maxControlLatency = 0.0
    var maxPTTGap = 0.0
    var lastAudioLog: UInt8 = 255
    var setupWindow: NSWindow!
    var panel: ControlPanel?
    var presentationStatus = "未启用"
    var menuIconActive: Bool?
    var menuItem: NSStatusItem!
    var enabledItem: NSMenuItem!
    var armed = false, terminating = false
    var hfpWarmup: HFPWarmup?
    var hfpRecovery: HFPWarmup?
    var nextHFPRecovery = Date.distantPast
    var lastHFPService: UInt8?
    var bleAllowed = false
    let audioSetupLimit: TimeInterval = 9
    let controlSetupLimit: TimeInterval = 18
    var connectionGeneration: UInt64 = 0
    var reconnectWork: DispatchWorkItem?
    var session: UInt32?
    var preparing = false, recording = false, finishing = false
    var deadline = Date.distantPast, lastPTT = Date.distantPast, lastStatus = Date.distantPast
    var notificationsReadyAt = Date.distantFuture
    var lastPing = Date.distantPast
    var leaseClock = PTTLeaseClock()
    var releaseAt: Date?
    var audioStoppedSince: Date?
    var previousInput: AudioObjectID?, selectedInput: AudioObjectID?
    var audioCode: UInt8 = 0
    var lastEventLog: String = ""
    var signalSources = [DispatchSourceSignal]()
    var inputGate = ControllerGate()
    var inputFrame: ControllerFrame?
    var lastInput = Date.distantPast, lastMotion = Date()
    var aPressTarget: ComposerTarget?
    var aPressHadDraft: Bool?
    var aActionPending = false
    let quotaReader=CodexQuotaReader()
    let desktopObserver=DesktopIPCObserver()
    var screenData=CodexScreenData()
    var lastScreenWrite=Date.distantPast,lastQuotaRead=Date.distantPast
    var lastIdentityPacket:Data?
    var screenTitle=""
    var titlePackets=[Data](),titlePacketIndex=0
    var titleGeneration:UInt16=0
    var titleRetryAt=Date.distantPast
    var titleLargeRejected=false
    var titleTransferStarted:Date?
    let targetQueue=DispatchQueue(label:"StickC.target",qos:.utility)
    var targetCheckPending=false
    var lastScreenSummary=""
    let catalog = CompletionCatalog()
    let catalogQueue = DispatchQueue(label: "StickC.completions", qos: .utility)
    var switchingChat = false
    var lastGyroFlags: UInt8?
    var pointerTestClicks=0
    var inputDiagnostics: BridgeInputDiagnostics?
    let routineLog=RotatingLog()
    var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        enabledItem = NSMenuItem(title: "启用手柄控制", action: #selector(toggleArmed), keyEquivalent: "")
        enabledItem.target = self; menu.addItem(enabledItem)
        let help = NSMenuItem(title: "配置与权限说明", action: #selector(showSetup), keyEquivalent: "")
        help.target = self; menu.addItem(help)
        let show=NSMenuItem(title:"显示控制窗口",action:#selector(showControlWindow),keyEquivalent:"")
        show.target=self;menu.addItem(show)
        loginItem=NSMenuItem(title:"登录时启动",action:#selector(toggleLoginItem),keyEquivalent:"")
        loginItem.target=self;menu.addItem(loginItem)
        let logs=NSMenuItem(title:"打开日志文件夹",action:#selector(openLogFolder),keyEquivalent:"")
        logs.target=self;menu.addItem(logs)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出并停止采音", action: #selector(quitBridge), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit); menuItem.menu = menu
        label(observe ? "观察模式" : "未启用")
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.abort("用户会话停用") }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.abort("屏幕休眠") }
        for number in [SIGTERM, SIGINT, SIGUSR1, SIGUSR2] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                if number == SIGUSR1 { self?.startInputDiagnostics() }
                else if number == SIGUSR2 { self?.stopInputDiagnostics() }
                else { self?.quitBridge() }
            }; source.resume(); signalSources.append(source)
        }
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        Timer.scheduledTimer(withTimeInterval: 1.0/60, repeats: true) { [weak self] _ in self?.pointerTick() }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.catalogQueue.async { [weak self] in _ = self?.catalog.scan() }
        }
        catalogQueue.async { _ = self.catalog.scan() }
        // Opening the central alone does not request a BLE connection.
        central = CBCentralManager(delegate: self, queue: .main)
        showWindow()
        refreshMaintenance()
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.resumeBluetooth() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] notification in
            guard let application=notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  application.processIdentifier==ProcessInfo.processInfo.processIdentifier else { return }
            self?.refreshMaintenance()
        }
        startTelemetry()
        if CommandLine.arguments.contains("--input-diagnostics") { startInputDiagnostics() }
        log("SunCodexIot 0.9.12; input v3 tilt supported; hardware-originated controller actions only; observe=\(observe); long-A release never submits")
        log("Application path=\(Bundle.main.bundlePath); \(LaunchAtLogin.summary); routine logs capped at 8MiB")
    }
    func startInputDiagnostics() {
        guard inputDiagnostics == nil,!terminating else { return }
        let trace=BridgeInputDiagnostics();inputDiagnostics=trace
        DispatchQueue.main.asyncAfter(deadline:.now()+43200) { [weak self,weak trace] in
            guard let self=self,let trace=trace,self.inputDiagnostics === trace else { return }
            self.stopInputDiagnostics()
        }
        log("Input diagnostics armed: internal callback + pointer timing; no extra BLE client; original 180ms guard")
    }
    func stopInputDiagnostics(completion: @escaping () -> Void = {}) {
        guard let trace=inputDiagnostics else { completion();return }
        inputDiagnostics=nil
        let directory=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/StickCBridge")
        trace.stop(directory:directory) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let url):self.log("Input diagnostics saved: \(url.path)")
                case .failure(let error):self.log("Input diagnostics failed: \(error)")
                }
                completion()
            }
        }
    }
    func openHFPThenBLE() {
        guard deviceBindingConfigured else { label("Configure your controller binding first"); return }
        guard !terminating, central?.state == .poweredOn, peripheral == nil,
              !bleAllowed, hfpWarmup == nil else { return }
        reconnectWork?.cancel(); reconnectWork = nil
        let attempt = HFPWarmup(address: controllerAddress)
        hfpWarmup = attempt
        log("Preparing target HFP output before BLE")
        func startBLE(_ playing: Bool, _ reason: String) {
            guard !terminating, central?.state == .poweredOn, hfpWarmup === attempt, !bleAllowed else { return }
            bleAllowed = true
            log("Starting BLE after HFP preparation: " + reason)
            if playing {
                // Release silent output even if BLE discovery or encryption never finishes.
                DispatchQueue.main.asyncAfter(deadline: .now() + controlSetupLimit) { [weak self, weak attempt] in
                    guard let self, let attempt, self.hfpWarmup === attempt else { return }
                    self.stopHFPWarmup("BLE setup limit")
                }
            } else {
                stopHFPWarmup("BLE fallback")
            }
            scan()
        }
        attempt.start(startBLE)
        DispatchQueue.main.asyncAfter(deadline: .now() + audioSetupLimit) {
            startBLE(false, "audio preparation timed out")
        }
    }
    func stopHFPWarmup(_ reason: String) {
        guard let attempt = hfpWarmup else { return }
        hfpWarmup = nil
        attempt.stop()
        log("HFP preparation ended: " + reason)
    }
    func updateHFPService(_ service: UInt8, controlReady: Bool, now: Date) {
        if service != lastHFPService {
            lastHFPService = service
            log("Device HFP service=\(service) (3=ready)")
        }
        if service == 3 {
            hfpRecovery?.stop()
            hfpRecovery = nil
            nextHFPRecovery = .distantPast
            return
        }
        guard deviceBindingConfigured, service == 0, controlReady, status?.isNotifying == true, !terminating,
              central?.state == .poweredOn, peripheral?.state == .connected,
              notificationsReadyAt != .distantFuture, hfpWarmup == nil, hfpRecovery == nil,
              session == nil, !finishing, now >= nextHFPRecovery else { return }
        let attempt = HFPWarmup(address: controllerAddress)
        hfpRecovery = attempt
        nextHFPRecovery = now.addingTimeInterval(15)
        log("Requesting HFP service recovery on existing BLE")
        attempt.reconnectService { [weak self, weak attempt] opened in
            guard let self, let attempt, self.hfpRecovery === attempt else { return }
            self.hfpRecovery = nil
            if !opened { self.log("HFP service recovery request failed") }
        }
    }
    func retryConnection(after delay: TimeInterval) {
        reconnectWork?.cancel(); reconnectWork=nil
        guard !terminating,central?.state == .poweredOn,peripheral==nil else { return }
        let generation=connectionGeneration
        let work=DispatchWorkItem { [weak self] in
            guard let self=self,!self.terminating,generation==self.connectionGeneration else { return }
            self.reconnectWork=nil;self.openHFPThenBLE()
        }
        reconnectWork=work
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
    }
    func invalidateBLE(_ reason: String, cancel: Bool) {
        connectionGeneration &+= 1
        bleAllowed = false
        stopHFPWarmup(reason)
        hfpRecovery?.stop(); hfpRecovery = nil
        nextHFPRecovery = .distantPast; lastHFPService = nil
        reconnectWork?.cancel();reconnectWork=nil
        abort(reason)
        let old=peripheral
        old?.delegate=nil;peripheral=nil
        control=nil;status=nil;ptt=nil;input=nil
        gate.reset();writes.reset();inputGate.reset()
        inputFrame=nil;aPressTarget=nil;aPressHadDraft=nil;latestFrame=nil
        lastInput = .distantPast;lastStatus = .distantPast;lastPTT = .distantPast;lastPing = .distantPast
        notificationsReadyAt = .distantFuture;audioCode=0;lastAudioLog=255;lastGyroFlags=nil
        lastIdentityPacket=nil;lastScreenWrite = .distantPast;titleLargeRejected=false
        titleRetryAt = .distantPast;prepareTitle()
        panel?.updateLinks(audio:nil,control:false)
        if central?.state == .poweredOn {
            central.stopScan()
            if cancel,let old=old { central.cancelPeripheralConnection(old) }
        }
        log("BLE transport invalidated generation=\(connectionGeneration) reason=\(reason)")
    }
    func resumeBluetooth() {
        guard !terminating,central?.state == .poweredOn else { return }
        if let device=peripheral {
            // A wake event is not a valid heartbeat. Do not retain pre-sleep handles.
            if device.state != .connected || Date().timeIntervalSince(lastStatus)>3 {
                invalidateBLE("Mac恢复后连接已失效",cancel:true)
                label("重连中");openHFPThenBLE()
            }
        } else { openHFPThenBLE() }
    }
    func log(_ message: String) {
        routineLog.append(message)
    }
    func label(_ text: String) {
        presentationStatus = text
        if menuIconActive != armed {
            menuItem.button?.image = SunBrand.mark(size: 18, active: armed, template: true)
            menuIconActive = armed
        }
        menuItem.button?.title = ""
        menuItem.button?.toolTip = "\(SunBrand.name) · \(text)"
        menuItem.button?.setAccessibilityLabel("\(SunBrand.name)，\(text)")
        panel?.updateStatus(text, armed: armed)
        enabledItem.title = armed ? "暂停手柄控制" : "启用手柄控制"
    }
    func showWindow() {
        setupWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        setupWindow.title = SunBrand.name; setupWindow.titleVisibility = .hidden
        setupWindow.titlebarAppearsTransparent = true; setupWindow.isReleasedWhenClosed = false
        let view = ControlPanel(frame: NSRect(x: 0, y: 0, width: 480, height: 560))
        view.widthAnchor.constraint(equalToConstant: 480).isActive = true
        view.onToggleControl = { [weak self] in self?.toggleArmed() }
        view.onToggleLogin = { [weak self] in self?.toggleLoginItem() }
        view.onOpenLogs = { [weak self] in self?.openLogFolder() }
        view.onPointerTest = { [weak self] in self?.pointerTest(nil) }
        view.onShowHelp = { [weak self] in self?.showSetup() }
        view.onDisclosureChanged = { [weak self] in self?.resizePanel() }
        panel = view; setupWindow.contentView = view
        view.updateStatus(presentationStatus, armed: armed)
        resizePanel(); setupWindow.center(); setupWindow.makeKeyAndOrderFront(nil)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = icon
        }
    }
    func resizePanel() {
        guard let panel = panel else { return }
        panel.layoutSubtreeIfNeeded()
        let height = panel.preferredHeight
        if height > 0 { setupWindow.setContentSize(NSSize(width: 480, height: height)) }
    }
    func startTelemetry() {
        desktopObserver.onEvidence={ [weak self] message in DispatchQueue.main.async { self?.log(message) } }
        quotaReader.onQuota={ [weak self] quota in DispatchQueue.main.async {
            guard let self=self,!self.terminating else { return }
            self.screenData.quota=quota;self.screenData.quotaAt=Date();self.lastScreenWrite = .distantPast
            self.publishTelemetry()
        } }
        desktopObserver.onState={ [weak self] id,state in DispatchQueue.main.async {
            guard let self=self,!self.terminating,self.screenData.target==id else { return }
            let changed=self.screenData.state != state
            if changed { self.lastScreenWrite = .distantPast }
            self.screenData.state=state;self.screenData.statusAt=Date()
            if changed { self.publishTelemetry() }
        } }
        if let executable=DesktopTarget.executable() { quotaReader.start(executable:executable) }
        desktopObserver.start()
        if let text=UserDefaults.standard.string(forKey:"screenTrackedChat"),let id=UUID(uuidString:text) { trackScreenChat(id) }
        Timer.scheduledTimer(withTimeInterval:0.5,repeats:true) { [weak self] _ in self?.telemetryTick() }
        Timer.scheduledTimer(withTimeInterval:0.08,repeats:true) { [weak self] _ in self?.titleTick() }
    }
    func trackScreenChat(_ id:UUID,title:String="") {
        if screenData.target==id {
            if !title.isEmpty,title != screenTitle { screenTitle=title;prepareTitle();publishTelemetry() }
            return
        }
        screenTitle=title
        screenData.target=id;screenData.state = .unknown;screenData.statusAt = .distantPast
        desktopObserver.follow(id);lastIdentityPacket=nil;lastScreenWrite = .distantPast
        prepareTitle()
        UserDefaults.standard.set(id.uuidString.lowercased(),forKey:"screenTrackedChat")
        log("Screen tracking local chat id=\(id.uuidString.lowercased())")
        publishTelemetry()
    }
    func clearScreenChat() {
        guard screenData.target != nil else { return }
        screenData.target=nil;screenData.state = .unknown;screenData.statusAt = .distantPast
        screenTitle="";titlePackets=[];titlePacketIndex=0
        desktopObserver.follow(nil);lastIdentityPacket=nil;lastScreenWrite = .distantPast
        log("Screen foreground selection unresolved; previous target cleared")
        publishTelemetry()
    }
    func prepareTitle() {
        titlePackets=[];titlePacketIndex=0;titleTransferStarted=nil
        guard let id=screenData.target,!screenTitle.isEmpty else { return }
        titleGeneration &+= 1
        // With-response alone may advertise long-write capacity. Bound by the
        // actual single ATT payload too, so prepared/fragmented writes are avoided.
        let limit=ScreenTitle.packetLimit(withResponse:peripheral?.maximumWriteValueLength(for:.withResponse) ?? 20,
            withoutResponse:peripheral?.maximumWriteValueLength(for:.withoutResponse) ?? 20,rejected:titleLargeRejected)
        titlePackets=ScreenTitle.packets(id:id,bitmap:ScreenTitle.bitmap(screenTitle),generation:titleGeneration,maxWriteBytes:limit)
        log("Screen title prepared generation=\(titleGeneration) packets=\(titlePackets.count) maxBytes=\(limit)")
    }
    func titleTick() {
        guard !observe,!terminating,session==nil,!preparing,!recording,!finishing,!switchingChat,inputFrame?.aDown != true,
              Date()>=titleRetryAt,titlePacketIndex<titlePackets.count,writes.active==nil,
              status?.isNotifying==true,peripheral?.state == .connected,
              lastIdentityPacket==screenData.identityPacket() else { return }
        let packet=titlePackets[titlePacketIndex]
        if titlePacketIndex==0 { titleTransferStarted=Date() }
        writes.offer(ControlWrite(opcode:packet[0],session:nil,payload:packet));pumpWrites()
    }
    func telemetryTick() {
        guard !terminating else { return }
        let now=Date()
        if !targetCheckPending,session==nil,!finishing,!switchingChat {
            targetCheckPending=true
            targetQueue.async { [weak self] in
                let selection=DesktopTarget.selection()
                DispatchQueue.main.async {
                    guard let self=self else { return };self.targetCheckPending=false
                    guard !self.terminating,self.session==nil,!self.finishing,!self.switchingChat else { return }
                    switch selection {
                    case .chat(let chat):self.trackScreenChat(chat.id,title:chat.title)
                    case .unresolved:self.clearScreenChat()
                    case .unavailable:break
                    }
                    self.publishTelemetry()
                }
            }
        }
        if now.timeIntervalSince(lastQuotaRead)>=30 { quotaReader.refresh();lastQuotaRead=now }
        publishTelemetry()
    }
    func publishTelemetry() {
        guard !terminating else { return }
        defer { titleTick() }
        let now=Date()
        let packet=screenData.packet(now:now,timezone:TimeZone(identifier:"Asia/Shanghai")!)
        let b=[UInt8](packet)
        let id=screenData.target.map { String($0.uuidString.lowercased().prefix(8)) } ?? "未同步"
        let percentage=b[3]&1 != 0 ? "\(b[4])%" : "--%"
        let reset:String
        if b[3]&2 != 0,let at=screenData.quota?.reset {
            let formatter=DateFormatter();formatter.timeZone=TimeZone(identifier:"Asia/Shanghai");formatter.dateFormat="MM/dd HH:mm"
            reset=formatter.string(from:Date(timeIntervalSince1970:Double(at)))
        } else { reset="未知" }
        let states=["未知","空闲","运行中","待批准","待输入","异常","未加载"]
        let summary="\(screenTitle.isEmpty ? "会话 \(id)" : screenTitle)：\(states[Int(b[2])]) · 周剩余 \(percentage)\n重置 \(reset)（北京时间；本机CLI登录账户）"
        panel?.updateTelemetry(title: screenTitle.isEmpty && screenData.target != nil ? "正在同步会话名称" : screenTitle,
            state: states[Int(b[2])], remaining: b[3]&1 != 0 ? b[4] : nil,
            resetTime: reset == "未知" ? "" : reset)
        if summary != lastScreenSummary { log("Screen state=\(b[2]) remaining=\(percentage) reset=\(reset) target=\(id)");lastScreenSummary=summary }
        guard !observe,session==nil,!preparing,!recording,!finishing,inputFrame?.aDown != true,now.timeIntervalSince(lastScreenWrite)>=5,
              status?.isNotifying==true,peripheral?.state == .connected else { return }
        let identity=screenData.identityPacket()
        if lastIdentityPacket != identity {
            writes.offer(ControlWrite(opcode:0x31,session:nil,payload:identity));lastIdentityPacket=identity
        }
        writes.offer(ControlWrite(opcode:0x30,session:nil,payload:packet));pumpWrites();lastScreenWrite=now
    }
    @objc func hideWindow() { setupWindow.orderOut(nil) }
    @objc func showControlWindow() { setupWindow.makeKeyAndOrderFront(nil) }
    func refreshMaintenance() {
        loginItem?.state=LaunchAtLogin.enabled ? .on:(LaunchAtLogin.pending ? .mixed:.off)
        panel?.updateMaintenance(enabled: LaunchAtLogin.enabled, pending: LaunchAtLogin.pending,
            version: "0.9.12", logStatus: routineLog.status)
    }
    @objc func toggleLoginItem() {
        do {
            if LaunchAtLogin.pending { LaunchAtLogin.openSettings() }
            else { try LaunchAtLogin.setEnabled(!LaunchAtLogin.enabled) }
            log(LaunchAtLogin.summary)
            refreshMaintenance()
        } catch {
            log("Login startup change failed: \(error.localizedDescription)")
            let alert=NSAlert();alert.messageText="登录启动设置未完成"
            alert.informativeText=error.localizedDescription;alert.addButton(withTitle:"知道了");alert.runModal()
            refreshMaintenance()
        }
    }
    @objc func openLogFolder() { NSWorkspace.shared.open(routineLog.directory) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlWindow();return true
    }
    @objc func pointerTest(_ sender: Any?) {
        pointerTestClicks += 1; panel?.updateClickCount(pointerTestClicks)
        log("Local click-test button count=\(pointerTestClicks)")
    }
    @objc func showSetup() {
        let alert = NSAlert(); alert.messageText = "SunCodexIot 设置与权限"
        alert.informativeText = "Codex 按住听写：Control+Option+Shift+D。\n系统设置→隐私与安全→设备控制和数据访问（旧版称辅助功能），授权 SunCodexIot。\nB双击开启倾斜微调后，保持当前舒服握姿约半秒定中心；回中停止，无需平放。\nA长按听写，松开留草稿；空框短按A接受灰字建议，再短按发送；已有草稿则直接发送。\nB单击轮换近48小时已完成的本机桌面会话，不恢复或开始任务。"
        alert.addButton(withTitle: "知道了"); alert.runModal()
    }
    @objc func toggleArmed() {
        if armed { armed = false; enabledItem.state = .off; inputFrame=nil; inputGate.reset(); aPressTarget=nil; abort("已停用"); label("未启用"); return }
        guard !observe else { label("观察模式不控制桌面"); return }
        guard NativeHold.bindingConfigured() else { label("先配置按住听写快捷键"); showSetup(); return }
        log("Enable requested; binding verified; AX=\(AXIsProcessTrusted())")
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options), CGPreflightPostEventAccess() else { label("等待辅助功能授权"); return }
        armed = true; enabledItem.state = .on; gate.reset(); inputGate.reset(); aPressTarget=nil; label("等待松开 A")
    }
    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central,!terminating else { return }
        log("BLE manager state=\(manager.state.rawValue)")
        if manager.state == .poweredOn { openHFPThenBLE() }
        else {
            invalidateBLE("蓝牙管理器状态\(manager.state.rawValue)",cancel:false)
            label(manager.state == .unauthorized ? "等待蓝牙授权" : "蓝牙未就绪")
        }
    }
    func scan() {
        guard !terminating, central?.state == .poweredOn,peripheral==nil else { return }
        if let device = central.retrievePeripherals(withIdentifiers: [expectedID]).first { connect(device) }
        else { central.scanForPeripherals(withServices: [serviceID]) }
    }
    func connect(_ device: CBPeripheral) {
        guard !terminating, central?.state == .poweredOn, bleAllowed, peripheral == nil else { return }
        reconnectWork?.cancel();reconnectWork=nil
        peripheral = device; device.delegate = self; central.stopScan(); central.connect(device)
        label("连接中")
    }
    func centralManager(_ manager: CBCentralManager, didDiscover device: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard manager === central,device.identifier == expectedID else { return }; connect(device)
    }
    func centralManager(_ manager: CBCentralManager, didConnect device: CBPeripheral) {
        guard manager === central,device === peripheral,!terminating,manager.state == .poweredOn else { return }
        device.discoverServices([serviceID])
    }
    func centralManager(_ manager: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        guard manager === central,device === peripheral,device.state == .disconnected,!terminating else { return }
        disconnected(error)
    }
    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        guard manager === central,device === peripheral,device.state == .disconnected,!terminating else { return }
        disconnected(error)
    }
    func disconnected(_ error: Error?) {
        log("BLE disconnected \(String(describing: error))")
        invalidateBLE("BLE断开",cancel:false);label("重连中")
        // A sleeping controller loses BOTH links; restore Classic before BLE,
        // reusing the existing central rather than allocating duplicate clients.
        retryConnection(after:2)
    }
    func peripheral(_ device: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard device === peripheral,!terminating,central?.state == .poweredOn else { return }
        abort("服务变更"); gate.reset(); control = nil; status = nil; ptt = nil; input=nil
        inputGate.reset(); inputFrame=nil; aPressTarget=nil
        writes.reset(); latestFrame = nil; notificationsReadyAt = .distantFuture
        lastIdentityPacket=nil;lastScreenWrite = .distantPast;prepareTitle()
        device.discoverServices([serviceID])
    }
    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peripheral,!terminating,central?.state == .poweredOn else { return }
        guard error == nil, let svc = device.services?.first(where: {$0.uuid == serviceID}) else { label("找不到服务"); return }
        device.discoverCharacteristics([statusID, controlID, pttID, inputID], for: svc)
    }
    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
        guard device === peripheral,!terminating,central?.state == .poweredOn else { return }
        guard error == nil else { label("发现特征失败"); return }
        log("Discovered characteristics: \(svc.characteristics?.map { $0.uuid.uuidString }.joined(separator: ",") ?? "none")")
        control = svc.characteristics?.first(where: {$0.uuid == controlID})
        status = svc.characteristics?.first(where: {$0.uuid == statusID})
        ptt = svc.characteristics?.first(where: {$0.uuid == pttID})
        input = svc.characteristics?.first(where: {$0.uuid == inputID})
        guard let status = status, let ptt = ptt, let input=input, control != nil else { label("需要刷新固件服务缓存"); log("PTT/input characteristic missing in Mac cache"); return }
        device.setNotifyValue(true, for: status)
        device.setNotifyValue(true, for: ptt)
        device.setNotifyValue(true, for: input)
    }
    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral,!terminating,central?.state == .poweredOn,
              characteristic === status || characteristic === ptt || characteristic === input else { return }
        if let error = error { log("Subscribe failed \(error)"); label("BLE加密失败"); return }
        if status?.isNotifying == true && ptt?.isNotifying == true && input?.isNotifying == true && notificationsReadyAt == .distantFuture {
            log("Encrypted status + PTT + controller notifications enabled")
            stopHFPWarmup("encrypted controls ready")
            gate.reset(); notificationsReadyAt = Date(); label(armed ? "就绪" : (observe ? "观察模式" : "未启用"))
            prepareTitle();publishTelemetry()
        }
    }
    func send(_ byte: UInt8, session: UInt32? = nil) {
        writes.offer(ControlWrite(opcode: byte, session: session)); pumpWrites()
    }
    func pumpWrites() {
        guard central?.state == .poweredOn,let p = peripheral, p.state == .connected, let c = control else { return }
        guard let command = writes.take() else { return }
        writeStarted = Date()
        leaseClock.submitted(command, at: ProcessInfo.processInfo.systemUptime)
        p.writeValue(command.data, for: c, type: .withResponse)
    }
    func peripheral(_ device: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral,characteristic === control,!terminating,central?.state == .poweredOn,
              let command = writes.complete() else { return }
        let latency = Date().timeIntervalSince(writeStarted)
        maxControlLatency = max(maxControlLatency, latency)
        if let error = error {
            log("Write rejected opcode=\(command.opcode) session=\(command.session.map(String.init) ?? "none"): \(error)")
            if command.opcode==0x33,command.data.count>20 {
                titleLargeRejected=true;prepareTitle();titleRetryAt=Date().addingTimeInterval(1)
                log("Screen title large write rejected; fallback to 20-byte packets for this connection")
            }
            if command.opcode==0x31 { lastIdentityPacket=nil;lastScreenWrite = .distantPast;prepareTitle() }
            // A lease can race with physical release. It must never cancel a new session.
            if command.opcode == 0x10, command.session == session, !finishing, latestFrame?.held == true {
                abort("设备拒绝启动握手")
            }
        } else if command.opcode == 0x10, command.session == session, !finishing, latestFrame?.held == true {
            readyAccepted = true
            log("READY acknowledged session=\(command.session!) latency=\(String(format: "%.3f", latency))s")
        } else if command.opcode == 0x12 && command.session == session { leaseAcks += 1 }
        if command.opcode == 1 && error == nil { log("PING acknowledged latency=\(String(format: "%.3f", latency))s") }
        else if command.opcode>=0x30 && error==nil { log("Screen write acknowledged opcode=\(command.opcode) latencyMs=\(Int(latency*1000))") }
        else if latency > 0.5 { log("Slow control response opcode=\(command.opcode) latency=\(String(format: "%.3f", latency))s") }
        if (0x32...0x34).contains(command.opcode),titlePacketIndex<titlePackets.count,command.data==titlePackets[titlePacketIndex] {
            if error==nil {
                titlePacketIndex+=1
                if titlePacketIndex==titlePackets.count {
                    let ms=titleTransferStarted.map { Int(Date().timeIntervalSince($0)*1000) } ?? -1
                    log("Screen title committed generation=\(titleGeneration) target=\(screenData.target?.uuidString.lowercased() ?? "none") packets=\(titlePackets.count) elapsedMs=\(ms)")
                }
            } else { prepareTitle();titleRetryAt=Date().addingTimeInterval(1) }
        }
        pumpWrites()
        // Continue on ACK, after any higher-priority queued control write.
        // The timer remains only as an idle/retry wake-up, never a per-packet delay.
        titleTick()
    }
    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral,!terminating,central?.state == .poweredOn,
              characteristic === status || characteristic === ptt || characteristic === input else { return }
        guard error == nil, let data = characteristic.value else { return }
        if characteristic.uuid == inputID { controllerUpdate(data); return }
        if characteristic.uuid == statusID {
            let b = [UInt8](data)
            guard b.count == 20, b[0] == 2, b[4] & 0x40 != 0 else { label("固件协议不匹配"); abort("协议不匹配"); return }
            let controlReady = b[4]&3 == 3
            panel?.updateLinks(audio: b[2] == 3, control: controlReady)
            audioCode = b[3]; lastStatus = Date()
            updateHFPService(b[2], controlReady: controlReady, now: lastStatus)
            if audioCode != lastAudioLog {
                lastAudioLog = audioCode
                log("Device audio=\(audioCode) source=\(b[1]) BLEflags=\(b[4])")
            }
            return
        }
        guard characteristic.uuid == pttID, let frame = PTTFrame(data) else { return }
        let gap = Date().timeIntervalSince(lastPTT)
        if session != nil {
            maxPTTGap = max(maxPTTGap, gap)
            if gap > 0.9 { log("Delayed PTT notification gap=\(String(format: "%.3f", gap))s") }
        }
        lastPTT = Date(); latestFrame = frame
        let line = "session=\(frame.session) phase=\(frame.phase) held=\(frame.held) joy=\(frame.joyReady) seq=\(frame.sequence)"
        if line != lastEventLog { log("PTT \(line)"); lastEventLog = line }
        if observe { return }
        if session == frame.session {
            if !frame.held {
                preparing = false; recording = false; readyAccepted = false
                writes.discard(session: frame.session)
            } else if frame.phase == 2 && !finishing {
                preparing = false; recording = true; label("录音中")
            }
        }
        switch gate.consume(frame) {
        case .begin(let id): begin(id)
        case .finish(let id):
            if session == id && !finishing && hold.down && releaseAt == nil {
                preparing = false; recording = false; readyAccepted = false
                releaseAt = Date().addingTimeInterval(0.25); log("JoyC restored; release native Hold after 250ms tail")
            }
        case .abort: abort("设备取消或重启")
        case .none: break
        }
    }
    func begin(_ id: UInt32) {
        inputFrame=nil; aPressTarget=nil
        guard armed, session == nil, !finishing, status?.isNotifying == true, ptt?.isNotifying == true,
              Date().timeIntervalSince(lastStatus) < 2, Date().timeIntervalSince(notificationsReadyAt) >= 2, NativeHold.bindingConfigured(),
              !AudioRoute.codexIsCapturing(), let target = NativeHold.composerTarget(),
              let input = AudioRoute.stickCInput() else {
            send(0x11, session: id); label("请先聚焦 Codex 输入框"); log("PTT rejected: preflight/target/binding/audio check"); return
        }
        previousInput = AudioRoute.defaultInput; selectedInput = input
        guard AudioRoute.setInput(input) else { restoreInput(); send(0x11, session: id); label("手柄输入选择失败"); return }
        guard hold.press(target) else { restoreInput(); send(0x11, session: id); label("无法启动原生听写"); return }
        session = id; preparing = true; recording = false; readySent = false; readyAccepted = false
        leaseClock.begin(id)
        let removed = writes.discardBackground()
        if removed.contains(where: { $0.opcode == 0x31 }) { lastIdentityPacket = nil }
        if !removed.isEmpty { lastScreenWrite = .distantPast }
        leaseAcks = 0; maxControlLatency = 0; maxPTTGap = 0
        releaseAt = nil; audioStoppedSince = nil; deadline = Date().addingTimeInterval(4)
        label("准备听写"); log("Hold DOWN session=\(id); selected HFP input; waiting Codex audio + SCO")
    }
    func abort(_ reason: String) {
        guard !finishing else { return }
        if let id = session { writes.discard(session: id); send(0x11, session: id) }
        if session != nil || hold.down {
            log("Abort/stop: \(reason)"); preparing = false; releaseAt = nil; releaseNative()
        }
    }
    func releaseNative() {
        guard !finishing else { return }
        hold.release(); preparing = false; recording = false; readySent = false; readyAccepted = false
        leaseClock.stop()
        releaseAt = nil; finishing = true
        deadline = Date().addingTimeInterval(4); audioStoppedSince = nil
        label("转写中"); log("Hold UP; no submit key; waiting input process to stop")
    }
    func restoreInput() {
        if let previous = previousInput, let selected = selectedInput, AudioRoute.defaultInput == selected {
            if !AudioRoute.setInput(previous) { log("Could not restore previous input") }
        }
        previousInput = nil; selectedInput = nil
    }
    func tick() {
        let now = Date()
        if now.timeIntervalSince(lastPing) >= 5, session == nil, !finishing, status?.isNotifying == true { send(1); lastPing = now }
        if writes.active != nil && now.timeIntervalSince(writeStarted) > 3 {
            invalidateBLE("BLE控制回执超时",cancel:true);label("重连中")
            retryConnection(after:2)
            return
        }
        if let id = session {
            if !finishing {
                if now.timeIntervalSince(lastPTT) > 3 {
                    abort("PTT通知超时 age=\(String(format: "%.3f", now.timeIntervalSince(lastPTT)))s")
                } else if !armed { abort("用户停用控制") }
                else if let reason = hold.targetMismatch() { abort("目标变化：\(reason)") }
            }
            if preparing {
                if now > deadline { abort("原生听写启动超时") }
                else if !readySent, audioCode >= 2, now.timeIntervalSince(lastStatus) < 2,
                        AudioRoute.defaultInput == selectedInput, AudioRoute.codexIsCapturing() {
                    readySent = true; send(0x10, session: id)
                    log("READY session=\(id); Codex input process and HFP verified; waiting device")
                }
            }
            if (recording || readyAccepted) && !finishing && releaseAt == nil && latestFrame?.held == true && leaseClock.renewalDue(at: ProcessInfo.processInfo.systemUptime) {
                send(0x12, session: id)
            }
            if let at = releaseAt, now >= at { releaseAt = nil; releaseNative() }
        }
        if finishing {
            if !AudioRoute.codexIsCapturing() {
                if audioStoppedSince == nil { audioStoppedSince = now }
                if now.timeIntervalSince(audioStoppedSince!) >= 0.3 {
                    restoreInput(); session = nil; finishing = false; releaseAt = nil; audioStoppedSince = nil
                    label(central?.state != .poweredOn ? "蓝牙未就绪" :
                        (peripheral?.state != .connected || status?.isNotifying != true ? "重连中" : (armed ? "就绪" : "未启用")))
                    log("Native input stopped; prior input restored; text stays in composer; no auto-submit")
                    log("Session control summary: leaseAcks=\(leaseAcks) maxResponse=\(String(format: "%.3f", maxControlLatency))s maxPTTGap=\(String(format: "%.3f", maxPTTGap))s")
                }
            } else if now > deadline {
                // Keep the physical mic muted and do not fall back to the Mac mic while capture persists.
                label("请手动停止听写"); deadline = now.addingTimeInterval(30)
                log("Native input still active after key-up; retained muted HFP route, no toggle/submit fallback")
            }
        }
    }
    @objc func quitBridge() {
        guard !terminating else { return }; terminating = true; armed = false
        stopHFPWarmup("app exit")
        hfpRecovery?.stop(); hfpRecovery = nil
        reconnectWork?.cancel();reconnectWork=nil
        quotaReader.stop();desktopObserver.stop()
        if let id = session { send(0x11, session: id) }
        send(3); hold.release()
        if !AudioRoute.codexIsCapturing() { restoreInput() }
        if central?.state == .poweredOn {
            central.stopScan()
            if let p = peripheral { central.cancelPeripheralConnection(p) }
        }
        log("Exiting: source muted, key up; no submit on exit")
        let flushed=DispatchGroup();flushed.enter()
        stopInputDiagnostics { flushed.leave() }
        flushed.enter();routineLog.flush { flushed.leave() }
        DispatchQueue.main.asyncAfter(deadline: .now()+0.5) {
            flushed.notify(queue:.main) { NSApplication.shared.terminate(nil) }
        }
    }
}

@available(macOS 14.2, *)
extension Bridge {
    func controllerUpdate(_ data: Data) {
        let received=inputDiagnostics.map { _ in BridgeInputDiagnostics.nowUS() }
        guard let frame=ControllerFrame(data) else { return }
        let decision=inputGate.consume(frame,enabled:armed && !observe)
        if let received=received { inputDiagnostics?.input(frame,receivedUS:received,accepted:decision.accepted) }
        if decision.rebooted { abort("控制器重启"); aPressTarget=nil }
        guard decision.accepted else { return }
        if inputFrame?.version != frame.version { log("Controller input protocol=\(frame.version)") }
        inputFrame=frame;lastInput=Date()
        let gyroFlags=frame.flags & 38
        if lastGyroFlags != gyroFlags {
            lastGyroFlags=gyroFlags; log("Controller gyro flags=\(gyroFlags) joyReady=\(frame.flags&1 != 0)")
            if armed && session==nil && !finishing && !switchingChat {
                label(frame.flags&2 == 0 ? "微调关" : (frame.flags&4 == 0 ? "微调不可用" : (frame.flags&32 == 0 ? "微调开" : "微调校准中")))
            }
        }
        if observe { return }
        if let id=decision.ack { send(0x20,session:id) }
        if decision.aPressed {
            aPressTarget = session==nil && !finishing && !switchingChat && !aActionPending ? NativeHold.composerTarget() : nil
            aPressHadDraft = aPressTarget.flatMap { NativeSend.hasDraft($0) }
        }
        guard let event=decision.event else { return }
        log("Physical controller event=\(event) id=\(frame.eventID) age=\(Int(frame.age)*100)ms")
        guard session==nil, !finishing, !preparing, !recording, !hold.down, !switchingChat else {
            log("Controller action ignored while dictation/switch is active"); return
        }
        switch event {
        case 1:
            guard !aActionPending, let target=aPressTarget, !AudioRoute.codexIsCapturing() else {
                aPressTarget=nil;label("聚焦消息框再点A");log("Physical send refused: missing press target or native capture active");return
            }
            let draftAtPress=aPressHadDraft
            let generation=connectionGeneration
            aPressTarget=nil
            aActionPending=true
            NativeSend.perform(expected:target,draftAtPress:draftAtPress,allowed: { [weak self] in
                guard let self=self else { return false }
                return generation==self.connectionGeneration && self.armed && !self.terminating && self.session==nil && !self.finishing &&
                    !self.switchingChat && self.peripheral?.state == .connected && !AudioRoute.codexIsCapturing()
            }) { [weak self] result in
                guard let self=self else { return }
                self.aActionPending=false
                guard generation==self.connectionGeneration else { return }
                self.label(result);self.log("Physical A action result: \(result)")
            }
        case 2:
            switchingChat=true;inputFrame=nil;aPressTarget=nil
            let generation=connectionGeneration
            catalogQueue.async {
                let next=self.catalog.next()
                DispatchQueue.main.async {
                    defer { self.switchingChat=false }
                    guard generation==self.connectionGeneration,self.armed, self.session==nil, !self.finishing, !self.terminating else { return }
                    guard let next=next, let url=URL(string:"codex://threads/\(next.id.uuidString.lowercased())") else {
                        self.label("没有最近完成会话");self.log("Physical B: no eligible completed desktop chat");return
                    }
                    let opened=NSWorkspace.shared.open(url)
                    if opened { self.trackScreenChat(next.id) }
                    self.label(opened ? "已切换完成会话" : "会话打开失败")
                    self.log("Physical B completion open=\(opened) id=\(next.id.uuidString.lowercased())")
                }
            }
        case 3:
            inputFrame=nil
            log("Physical center click posted=\(NativePointer.click())")
        default: break
        }
    }
    func pointerTick() {
        let now=Date(),dt=min(0.04,max(0,now.timeIntervalSince(lastMotion)));lastMotion=now
        let trace=inputDiagnostics
        let at=trace.map { _ in BridgeInputDiagnostics.nowUS() } ?? 0
        let gap=trace?.mainPulse(at:at) ?? 0
        let allowed=armed && !observe && !terminating && session==nil && !finishing && !switchingChat && input?.isNotifying==true
        let age=now.timeIntervalSince(lastInput)
        guard allowed,age<0.18,let frame=inputFrame else {
            trace?.pointer(inputFrame,at:at,gapUS:gap,ageMS:age*1000,reason:allowed ? "stale-or-missing":"inactive")
            return
        }
        let (vx,vy)=ControllerMotion.velocity(frame)
        NativePointer.move(dx:vx*dt,dy:vy*dt)
        trace?.pointer(frame,at:at,gapUS:gap,ageMS:age*1000,reason:abs(vx)+abs(vy)>0.01 ? "move-call":"neutral",
                       outputCostUS:trace == nil ? 0:BridgeInputDiagnostics.nowUS()-at)
    }
}

if CommandLine.arguments.contains("--check-config") {
    print("Hold binding configured=\(NativeHold.bindingConfigured())")
    print("Accessibility for this app=\(AXIsProcessTrusted())")
    print("StickC audio input present=\(AudioRoute.stickCInput() != nil)")
    exit(0)
}
if CommandLine.arguments.contains("--check-completions") {
    let rows=CompletionCatalog().scan()
    print("Completed local desktop chats=\(rows.count)")
    for item in rows.prefix(8) { print("\(item.id.uuidString.lowercased()) \(ISO8601DateFormatter().string(from:item.completedAt))") }
    exit(0)
}
if CommandLine.arguments.contains("--check-target") {
    switch DesktopTarget.selection() {
    case .chat(let chat):print("Passive foreground chat id=\(chat.id.uuidString.lowercased()) title=\(chat.title)")
    case .unresolved:print("Passive foreground chat unresolved")
    case .unavailable:print("Passive foreground chat unavailable")
    };exit(0)
}
if CommandLine.arguments.contains("--check-telemetry") {
    guard let executable=DesktopTarget.executable() else { fputs("Codex executable unavailable\n",stderr);exit(2) }
    let quota=CodexQuotaReader(),observer=DesktopIPCObserver()
    observer.onEvidence={ print($0) }
    quota.onQuota={ value in
        print("Read-only quota remaining=\(value.map { String($0.remaining) } ?? "unknown") reset=\(value?.reset.map(String.init) ?? "unknown")")
    }
    observer.onState={ id,state in print("Read-only desktop id=\(id.uuidString.lowercased()) state=\(state.rawValue)") }
    quota.start(executable:executable)
    if let n=CommandLine.arguments.firstIndex(of:"--thread"),n+1<CommandLine.arguments.count,let id=UUID(uuidString:CommandLine.arguments[n+1]) {
        observer.follow(id);observer.start()
    }
    RunLoop.current.run(until:Date().addingTimeInterval(15))
    observer.stop();quota.stop();RunLoop.current.run(until:Date().addingTimeInterval(1.5));exit(0)
}
if CommandLine.arguments.contains("--help") {
    print("SunCodexIot 0.9.12: input v1/v3; joystick/click/tilt; physical A short accepts prediction into empty focused composer or submits an existing draft; A hold dictates without auto-submit; B short opens completed local chats. --observe never posts input or opens chats. --check-completions lists lifecycle metadata only. Startup DISARMED; macOS14.2+; Hold shortcut=Control+Option+Shift+D. Login startup uses SMAppService; routine logs capped at 8MiB. --login-status is read-only.")
    exit(0)
}
if CommandLine.arguments.contains("--login-status") {
    print("\(LaunchAtLogin.summary); bundle=\(Bundle.main.bundlePath)");exit(0)
}
if #available(macOS 14.2, *) {
    if let id=Bundle.main.bundleIdentifier,
       let running=NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{$0.processIdentifier != ProcessInfo.processInfo.processIdentifier}) {
        running.activate();exit(0)
    }
    let app = NSApplication.shared
    let bridge = Bridge(); app.delegate = bridge; app.setActivationPolicy(.accessory); app.run()
} else { fputs("macOS 14.2+ required for read-only audio-process readiness check\n", stderr); exit(2) }
