import AppKit
import ApplicationServices
import ServiceManagement

private let modifierOptions: [(String, CGEventFlags)] = [
    ("Control", .maskControl), ("Option", .maskAlternate),
    ("Command", .maskCommand), ("Shift", .maskShift),
]
private let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
private let defaultModifiers: CGEventFlags = [.maskControl, .maskAlternate]
private let soundOptions = ["None", "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

private func shortcutLabel(_ flags: CGEventFlags) -> String {
    let names = modifierOptions.filter { flags.contains($0.1) }.map { $0.0 }
    return names.joined(separator: " + ")
}

final class ShortcutRecorder: NSButton {
    var onRecord: ((CGEventFlags) -> Void)?
    private var recording = false
    private var recorded: CGEventFlags = []

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        recording = true
        recorded = []
        title = "Press shortcut…"
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        if recording {
            recording = false
            onRecord?([])
        }
        return super.resignFirstResponder()
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { return }
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)).intersection(modifierMask)
        if !flags.isEmpty {
            recorded.formUnion(flags)
            title = shortcutLabel(recorded)
        } else if !recorded.isEmpty {
            recording = false
            onRecord?(recorded)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            recording = false
            onRecord?([])
        } else {
            NSSound.beep()
        }
    }
}

final class LiftLink: NSObject, NSApplicationDelegate {
    private enum LinkTarget {
        case url(String)
        case contextMenu(AXUIElement, prefix: String)
    }

    private enum LinkResult {
        case url(String, clipboardChangeCount: Int? = nil)
        case noLink(clipboardUnchanged: Bool = true)
    }

    private struct CopyToast {
        let panel: NSPanel
        let title: NSTextField
        let detail: NSTextField
        let icon: NSImageView
    }

    private static let copyCheckmark = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Success")
    private static let stackedCheckmark: NSImage? = {
        guard let checkmark = copyCheckmark else { return nil }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let front = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width * 0.82, height: bounds.height * 0.82)
            let back = NSRect(x: bounds.maxX - front.width, y: bounds.maxY - front.height, width: front.width, height: front.height)
            let mask = CGMutablePath()
            mask.addRect(bounds)
            mask.addEllipse(in: front.insetBy(dx: -1, dy: -1))
            context.saveGState()
            context.addPath(mask)
            context.clip(using: .evenOdd)
            context.setFillColor(NSColor.black.cgColor)
            context.fillEllipse(in: back)
            context.restoreGState()
            checkmark.draw(in: front)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Success"
        return image
    }()

    private var status: NSStatusItem!
    private var tap: CFMachPort?
    private var swallowedDown = false
    private let linkQueue = DispatchQueue(label: "LiftLink.link", qos: .userInitiated)
    private var chainID = 0
    private var copiedChainID = -1
    private var copiedLinks: [String] = []
    private var messageClear: DispatchWorkItem?
    private var settingsWindow: NSWindow?
    private var toast: CopyToast?
    private var toastChainID: Int?
    private var toastDismissal: DispatchWorkItem?
    private var shortcutButton: ShortcutRecorder?
    private var loginButton: NSButton?
    private var loginStatus: NSTextField?
    private var shortcutItem: NSMenuItem?
    private var soundMenu: NSPopUpButton?
    private var soundName: String { UserDefaults.standard.string(forKey: "sound") ?? "Frog" }
    private var modifiers: CGEventFlags {
        guard UserDefaults.standard.object(forKey: "modifiers") != nil else { return defaultModifiers }
        return CGEventFlags(rawValue: UInt64(UserDefaults.standard.integer(forKey: "modifiers")))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "link", accessibilityDescription: "LiftLink")
        let menu = NSMenu()
        shortcutItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(shortcutItem!)
        updateShortcutTitle()
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(withTitle: "Open Accessibility Settings…", action: #selector(openAccessibilitySettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit LiftLink", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu

        guard AXIsProcessTrusted() else {
            status.button?.title = "  Accessibility required"
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                self.startClickMonitor()
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            promptForAccessibility()
            return
        }
        startClickMonitor()
    }

    private func promptForAccessibility() {
        let alert = NSAlert()
        alert.messageText = "Enable Accessibility for LiftLink"
        alert.informativeText = "LiftLink needs permission to detect your copy shortcut in other apps. You can grant access in System Settings."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openAccessibilitySettings()
        }
    }

    private func startClickMonitor() {
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<LiftLink>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else {
            status.button?.title = "  Click monitor unavailable"
            status.menu?.insertItem(NSMenuItem(title: "Quit and reopen LiftLink", action: nil, keyEquivalent: ""), at: 0)
            return
        }
        status.button?.title = ""
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            swallowedDown = false
            chainID += 1
            scheduleToastDismissal()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged && !event.flags.intersection(modifierMask).isSuperset(of: modifiers) {
            if toastChainID == chainID { scheduleToastDismissal() }
            chainID += 1
        }
        if type == .leftMouseUp && swallowedDown {
            swallowedDown = false
            return nil
        }
        guard type == .leftMouseDown, event.flags.intersection(modifierMask) == modifiers else {
            return Unmanaged.passUnretained(event)
        }
        swallowedDown = true
        let point = event.location
        let clickChainID = chainID
        linkQueue.async { [weak self] in
            var target = Self.linkTarget(at: point)
            for _ in 0..<3 where target == nil {
                Thread.sleep(forTimeInterval: 0.1)
                target = Self.linkTarget(at: point)
            }
            let result: LinkResult
            switch target {
            case .url(let destination):
                result = .url(destination)
            case .contextMenu(let element, let prefix):
                result = Self.copyLinkFromContextMenu(of: element, prefix: prefix)
            case nil:
                result = .noLink()
            }
            // Publish this click before the next menu action reads the clipboard.
            DispatchQueue.main.sync {
                guard let self else { return }
                let clipboard = NSPasteboard.general
                if case .url(let url, let changeCount) = result,
                   changeCount == nil || changeCount == clipboard.changeCount {
                    if self.copiedChainID != clickChainID {
                        self.copiedChainID = clickChainID
                        self.copiedLinks = []
                    }
                    self.copiedLinks.append(url)
                    clipboard.clearContents()
                    clipboard.setString(self.copiedLinks.joined(separator: "\n"), forType: .string)
                    let count = self.copiedLinks.count
                    let message = count == 1 ? "Link copied" : "\(count) links copied"
                    self.show(message)
                    self.showToast(message, copyCount: count, detail: destinationLabel(url), chainID: clickChainID)
                    self.playSound()
                } else {
                    self.show("No link found")
                    let detail: String
                    if case .noLink(clipboardUnchanged: true) = result {
                        detail = "Clipboard unchanged"
                    } else {
                        detail = "Clipboard may have changed"
                    }
                    self.showToast("No link found", copyCount: 0, detail: detail, chainID: clickChainID)
                    NSSound.beep()
                }
            }
        }
        return nil
    }

    private static func linkTarget(at point: CGPoint) -> LinkTarget? {
        let system = AXUIElementCreateSystemWide()
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success else { return nil }
        var current = found
        var menuTarget: LinkTarget?
        for _ in 0..<5 {
            guard let element = current else { break }
            let role = attribute(kAXRoleAttribute, of: element) as? String
            if role == "AXLink",
               let url = attribute(kAXURLAttribute, of: element) as? URL,
               let scheme = url.scheme, !scheme.isEmpty {
                return .url(url.absoluteString)
            }
            // Chromium exposes descriptions from aria-describedby as archived AXCustomContent.
            if role == kAXButtonRole,
               let archive = attribute("AXCustomContent", of: element) as? Data,
               let url = fileLink(fromCustomContent: archive) {
                return .url(url)
            }
            if role == kAXStaticTextRole, let text = attribute(kAXValueAttribute, of: element) as? String {
                if let prefix = truncatedWebLinkPrefix(text) {
                    if menuTarget == nil { menuTarget = .contextMenu(element, prefix: prefix) }
                } else if let url = standaloneLink(text) {
                    return .url(url)
                }
            }
            current = elementAttribute(kAXParentAttribute, of: element)
        }
        return menuTarget
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func elementAttribute(_ name: String, of element: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: element), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func copyLinkFromContextMenu(of element: AXUIElement, prefix: String) -> LinkResult {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return .noLink() }
        let app = AXUIElementCreateApplication(pid)
        func focusedMenu() -> AXUIElement? {
            guard let focused = elementAttribute(kAXFocusedUIElementAttribute, of: app),
                  (attribute(kAXRoleAttribute, of: focused) as? String) == kAXMenuRole else { return nil }
            return focused
        }

        guard focusedMenu() == nil,
              AXUIElementPerformAction(element, kAXShowMenuAction as CFString) == .success else { return .noLink() }
        var menu = focusedMenu()
        for _ in 0..<4 where menu == nil {
            Thread.sleep(forTimeInterval: 0.05)
            menu = focusedMenu()
        }
        guard let menu else { return .noLink() }
        defer { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
        guard let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] else { return .noLink() }
        // shortcut: match English copy commands until apps expose a language-independent action.
        guard let copy = items.first(where: { item in
            guard (attribute(kAXRoleAttribute, of: item) as? String) == kAXMenuItemRole,
                  let title = (attribute(kAXTitleAttribute, of: item) as? String)?.lowercased() else { return false }
            return title == "copy link" || title == "copy link address"
        }) else { return .noLink() }

        guard let currentMenu = focusedMenu(), CFEqual(currentMenu, menu) else { return .noLink() }
        let clipboard = NSPasteboard.general
        let changeCount = clipboard.changeCount
        guard AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success else {
            return .noLink(clipboardUnchanged: false)
        }
        for _ in 0..<4 where clipboard.changeCount == changeCount {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let copiedCount = clipboard.changeCount
        // The clipboard does not identify who wrote an unexpected value.
        guard copiedCount != changeCount,
              let text = clipboard.string(forType: .string),
              let url = copiedWebLink(text, matching: prefix),
              clipboard.changeCount == copiedCount else { return .noLink(clipboardUnchanged: false) }
        return .url(url, clipboardChangeCount: copiedCount)
    }

    private func updateShortcutTitle() {
        shortcutItem?.title = shortcutLabel(modifiers) + " + Click to copy"
        shortcutButton?.title = shortcutLabel(modifiers)
    }

    @objc private func openAccessibilitySettings() {
        // Keep the legacy URL for macOS 13 and later.
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 335), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "LiftLink Settings"
            window.isReleasedWhenClosed = false
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            window.contentView?.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
                stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20),
                stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20),
            ])
            stack.addArrangedSubview(NSTextField(labelWithString: "Hold these keys and click a link:"))
            let recorder = ShortcutRecorder(title: shortcutLabel(modifiers), target: nil, action: nil)
            recorder.onRecord = { [weak self] flags in
                guard let self else { return }
                if !flags.isEmpty {
                    UserDefaults.standard.set(Int(flags.rawValue), forKey: "modifiers")
                }
                self.updateShortcutTitle()
            }
            shortcutButton = recorder
            stack.addArrangedSubview(recorder)
            stack.addArrangedSubview(NSTextField(wrappingLabelWithString: "Click the shortcut, then press your modifier keys. Press Escape to cancel."))
            stack.addArrangedSubview(NSTextField(labelWithString: "Copy sound:"))
            let soundRow = NSStackView()
            soundRow.orientation = .horizontal
            soundRow.spacing = 12
            let sounds = NSPopUpButton()
            sounds.addItems(withTitles: soundOptions)
            sounds.selectItem(withTitle: soundName)
            sounds.target = self
            sounds.action = #selector(changeSound)
            soundMenu = sounds
            soundRow.addArrangedSubview(sounds)
            soundRow.addArrangedSubview(NSButton(title: "Preview", target: self, action: #selector(previewSound)))
            stack.addArrangedSubview(soundRow)
            let login = NSButton(checkboxWithTitle: "Open at login", target: self, action: #selector(changeLogin))
            loginButton = login
            stack.addArrangedSubview(login)
            let status = NSTextField(wrappingLabelWithString: "")
            loginStatus = status
            stack.addArrangedSubview(status)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
            let versionLabel = NSTextField(labelWithString: "Version \(version)")
            versionLabel.textColor = .secondaryLabelColor
            stack.addArrangedSubview(versionLabel)
            window.center()
            settingsWindow = window
        }
        refreshLoginStatus()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func changeSound() {
        guard let title = soundMenu?.selectedItem?.title else { return }
        UserDefaults.standard.set(title, forKey: "sound")
    }

    @objc private func previewSound() {
        playSound()
    }

    private func playSound() {
        if soundName != "None" { NSSound(named: soundName)?.play() }
    }

    private func refreshLoginStatus() {
        let state = SMAppService.mainApp.status
        loginButton?.state = (state == .enabled || state == .requiresApproval) ? .on : .off
        loginStatus?.stringValue = state == .requiresApproval ? "Allow LiftLink in System Settings > General > Login Items." : ""
    }

    @objc private func changeLogin() {
        do {
            if loginButton?.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLoginStatus()
        } catch {
            refreshLoginStatus()
            loginStatus?.stringValue = "Could not update login item: \(error.localizedDescription)"
        }
    }

    private func showToast(_ message: String, copyCount: Int, detail: String, chainID: Int) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        toastDismissal?.cancel()
        toastDismissal = nil

        let isNew = self.toast == nil
        let toast = self.toast ?? makeToast()
        self.toast = toast
        toastChainID = chainID
        toast.title.stringValue = message
        toast.detail.stringValue = detail

        let success = copyCount > 0
        switch copyCount {
        case 0:
            toast.icon.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Failure")
        case 1:
            toast.icon.image = Self.copyCheckmark
        default:
            toast.icon.image = Self.stackedCheckmark
        }
        toast.icon.contentTintColor = success ? .systemGreen : .systemRed

        let bounds = screen.visibleFrame
        let width = success
            ? min(max(300, ceil(toast.detail.intrinsicContentSize.width) + 60), 560, bounds.width - 48)
            : 300
        let frame = NSRect(x: bounds.maxX - width - 24, y: bounds.minY + 24, width: width, height: 56)
        toast.panel.setFrame(frame, display: true)
        if isNew {
            toast.panel.alphaValue = 0
            toast.panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                toast.panel.animator().alphaValue = 1
            }
        }
        if chainID != self.chainID { scheduleToastDismissal() }
    }

    private func makeToast() -> CopyToast {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 56), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.masksToBounds = true
        let icon = NSImageView()
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 14, weight: .medium)
        let detailLabel = NSTextField(labelWithString: "")
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.maximumNumberOfLines = 1
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [label, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [icon, text])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 10
        content.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            detailLabel.widthAnchor.constraint(equalTo: text.widthAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            content.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        panel.contentView = view
        return CopyToast(panel: panel, title: label, detail: detailLabel, icon: icon)
    }

    private func scheduleToastDismissal() {
        guard toast != nil else { return }
        toastDismissal?.cancel()
        let dismissal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toast?.panel.orderOut(nil)
            self.toast = nil
            self.toastChainID = nil
            self.toastDismissal = nil
        }
        toastDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: dismissal)
    }

    private func show(_ message: String) {
        messageClear?.cancel()
        status.button?.title = "  \(message)"
        let clear = DispatchWorkItem { [weak self] in self?.status.button?.title = "" }
        messageClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: clear)
    }
}

let app = NSApplication.shared
let delegate = LiftLink()
app.delegate = delegate
app.run()
