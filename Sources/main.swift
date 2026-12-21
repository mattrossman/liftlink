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
        case contextMenu(AXUIElement, TruncatedWebLink)
    }

    private enum LinkResult {
        case url(String, clipboardChangeCount: Int? = nil)
        case noLink(clipboardUnchanged: Bool = true)
    }

    private final class MenuOpening {
        var menu: AXUIElement?
    }

    private struct CopyToast {
        let panel: NSPanel
        let title: NSTextField
        let count: ToastCount
        let icon: NSImageView
        let missedLinkNotice: NSTextField
        let journal: ToastJournal
    }

    private struct ToastCount {
        let viewport: NSView
        let current: NSTextField
        let outgoing: NSTextField
    }

    private struct ToastRow {
        let view: NSView
        let label: NSTextField
        let dot: NSImageView
    }

    private struct ToastJournal {
        let viewport: NSView
        let rows: [ToastRow]
        let departing: ToastRow
        let overflow: NSTextField
    }

    private static let toastMaximumRows = 10
    private static let toastRowHeight: CGFloat = 22
    private static let toastWidth: CGFloat = 300
    private static let toastSingleHeight: CGFloat = 62
    private static let toastBottomInset: CGFloat = 8
    private static let toastOverflowHeight: CGFloat = 18

    private var status: NSStatusItem!
    private var tap: CFMachPort?
    private var swallowedDown = false
    private let linkQueue = DispatchQueue(label: "LiftLink.link", qos: .userInitiated)
    private var chainID = 0
    private var copiedChainID = -1
    private var copiedLinks: [String] = []
    private var copiedClipboardChangeCount: Int?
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
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) {
            return Unmanaged.passUnretained(event)
        }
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
        copyLink(at: event.location, chainID: chainID)
        return nil
    }

    private func copyLink(at point: CGPoint, chainID clickChainID: Int) {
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
            case .contextMenu(let element, let preview):
                result = Self.copyLinkFromContextMenu(of: element, matching: preview)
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
                    let writtenChangeCount = clipboard.clearContents()
                    let written = clipboard.setString(self.copiedLinks.joined(separator: "\n"), forType: .string)
                    self.copiedClipboardChangeCount = written ? writtenChangeCount : nil
                    let count = self.copiedLinks.count
                    let message = count == 1 ? "Link copied" : "\(count) links copied"
                    self.show(message)
                    self.showCopiedLinks(chainID: clickChainID)
                    self.playSound()
                } else {
                    self.show("No link found")
                    if self.copiedClipboardChangeCount == clipboard.changeCount {
                        self.showCopiedLinks(chainID: clickChainID, missed: true)
                    } else {
                        let detail: String
                        if case .noLink(clipboardUnchanged: true) = result {
                            detail = "Clipboard unchanged"
                        } else {
                            detail = "Clipboard may have changed"
                        }
                        self.showToast(copyCount: 0, previews: [detail], chainID: clickChainID)
                    }
                    NSSound.beep()
                }
            }
        }
    }

    private static func linkTarget(at point: CGPoint) -> LinkTarget? {
        var current = element(at: point)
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
                if let preview = TruncatedWebLink(text) {
                    if menuTarget == nil { menuTarget = .contextMenu(element, preview) }
                } else if let url = standaloneLink(text) {
                    return .url(url)
                }
            }
            current = elementAttribute(kAXParentAttribute, of: element)
        }
        return menuTarget
    }

    private static func element(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success else { return nil }
        return found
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

    private static func copyLinkFromContextMenu(of element: AXUIElement, matching preview: TruncatedWebLink) -> LinkResult {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return .noLink() }
        let app = AXUIElementCreateApplication(pid)
        func focusedMenu() -> AXUIElement? {
            var current = elementAttribute(kAXFocusedUIElementAttribute, of: app)
            for _ in 0..<5 {
                guard let node = current else { break }
                if (attribute(kAXRoleAttribute, of: node) as? String) == kAXMenuRole { return node }
                current = elementAttribute(kAXParentAttribute, of: node)
            }
            return nil
        }

        // Opening the menu while the original click is still down can race with its release.
        for _ in 0..<20 where CGEventSource.buttonState(.hidSystemState, button: .left) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard !CGEventSource.buttonState(.hidSystemState, button: .left),
              focusedMenu() == nil else { return .noLink() }
        let opening = MenuOpening()
        var observer: AXObserver?
        AXObserverCreate(pid, { _, menu, _, context in
            guard let context else { return }
            Unmanaged<MenuOpening>.fromOpaque(context).takeUnretainedValue().menu = menu
        }, &observer)
        let runLoop = CFRunLoopGetCurrent()
        let menuOpened = kAXMenuOpenedNotification as CFString
        let source: CFRunLoopSource?
        if let observer,
           AXObserverAddNotification(observer, app, menuOpened, Unmanaged.passUnretained(opening).toOpaque()) == .success {
            source = AXObserverGetRunLoopSource(observer)
            CFRunLoopAddSource(runLoop, source, .defaultMode)
        } else {
            source = nil
        }
        defer {
            if let source, let observer {
                CFRunLoopRemoveSource(runLoop, source, .defaultMode)
                AXObserverRemoveNotification(observer, app, menuOpened)
            }
        }
        var menu: AXUIElement?
        for attempt in 0..<2 where menu == nil {
            guard attempt == 0 || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  AXUIElementPerformAction(element, kAXShowMenuAction as CFString) == .success else { return .noLink() }
            menu = focusedMenu()
            for _ in 0..<4 where menu == nil {
                if source == nil {
                    Thread.sleep(forTimeInterval: 0.05)
                } else {
                    CFRunLoopRunInMode(.defaultMode, 0.05, true)
                }
                menu = focusedMenu() ?? opening.menu
            }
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

        let clipboard = NSPasteboard.general
        let changeCount = clipboard.changeCount
        var actions: CFArray?
        AXUIElementCopyActionNames(copy, &actions)
        // Slack's editor menu can report a successful AXPress without copying.
        let needsClick = (actions as? [String])?.contains(kAXPressAction) == false
        let attempts = needsClick ? 2 : 1
        var attemptedCopy = false
        for _ in 0..<attempts where clipboard.changeCount == changeCount {
            guard focusedMenu().map({ CFEqual($0, menu) }) ?? needsClick else { break }
            let pointer: (restorePosition: CGPoint, menuPosition: CGPoint)?
            if needsClick {
                guard let click = clickMenuItem(copy, pid: pid) else { break }
                pointer = click
            } else {
                guard AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success else {
                    return .noLink(clipboardUnchanged: false)
                }
                pointer = nil
            }
            attemptedCopy = true
            for _ in 0..<4 where clipboard.changeCount == changeCount {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if let pointer,
               let current = CGEvent(source: nil)?.location,
               cursorIsNear(current, pointer.menuPosition) {
                CGWarpMouseCursorPosition(pointer.restorePosition)
            }
        }
        guard attemptedCopy else { return .noLink() }
        let copiedCount = clipboard.changeCount
        // The clipboard does not identify who wrote an unexpected value.
        guard copiedCount != changeCount,
              let text = clipboard.string(forType: .string),
              let url = preview.destination(from: text),
              clipboard.changeCount == copiedCount else { return .noLink(clipboardUnchanged: false) }
        return .url(url, clipboardChangeCount: copiedCount)
    }

    private static func cursorIsNear(_ location: CGPoint, _ point: CGPoint) -> Bool {
        abs(location.x - point.x) <= 1 && abs(location.y - point.y) <= 1
    }

    private static func clickMenuItem(_ item: AXUIElement, pid: pid_t) -> (restorePosition: CGPoint, menuPosition: CGPoint)? {
        guard let position = attribute(kAXPositionAttribute, of: item),
              let dimensions = attribute(kAXSizeAttribute, of: item),
              CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(dimensions) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        guard point.x.isFinite, point.y.isFinite else { return nil }

        var hit = element(at: point)
        for _ in 0..<5 {
            guard let node = hit else { return nil }
            if CFEqual(node, item) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let pointerBeforeClick = CGEvent(source: nil)?.location,
                      let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                      let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else { return nil }
                for event in [down, up] {
                    event.flags = []
                    event.setIntegerValueField(.mouseEventClickState, value: 1)
                }
                down.post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.05)
                var restorePosition = pointerBeforeClick
                if let current = CGEvent(source: nil)?.location, !cursorIsNear(current, point) {
                    restorePosition = current
                }
                up.post(tap: .cghidEventTap)
                return (restorePosition, point)
            }
            hit = elementAttribute(kAXParentAttribute, of: node)
        }
        return nil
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

    private func showCopiedLinks(chainID: Int, missed: Bool = false) {
        let previews = copiedLinks.suffix(Self.toastMaximumRows).reversed().map(destinationLabel)
        showToast(copyCount: copiedLinks.count, previews: previews, chainID: chainID, missed: missed)
    }

    private func showToast(copyCount: Int, previews: [String], chainID: Int, missed: Bool = false) {
        guard !previews.isEmpty,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        toastDismissal?.cancel()
        toastDismissal = nil

        if missed, let toast, toast.panel.screen == screen,
           toast.count.current.stringValue == String(copyCount) {
            toastChainID = chainID
            toast.missedLinkNotice.isHidden = false
            if chainID != self.chainID { scheduleToastDismissal() }
            return
        }

        let isNew = self.toast == nil
        let toast = self.toast ?? makeToast()
        let success = copyCount > 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let sameScreen = toast.panel.screen == screen
        let advancesChain = !missed && copyCount > 1 && !toast.count.current.stringValue.isEmpty
            && toastChainID == chainID && sameScreen && !reduceMotion
        let bounds = screen.visibleFrame
        let availableHeight = bounds.height - 48 - Self.toastSingleHeight - Self.toastOverflowHeight
        let visibleLimit = max(1, min(Self.toastMaximumRows, 1 + Int(availableHeight / Self.toastRowHeight)))
        let visibleCount = min(visibleLimit, previews.count)
        let overflow = max(0, copyCount - visibleCount)
        let overflowHeight = overflow > 0 ? Self.toastOverflowHeight : 0

        self.toast = toast
        toastChainID = chainID
        toast.missedLinkNotice.isHidden = !missed
        updateToastTitle(toast, copyCount: copyCount, animated: advancesChain)
        updateToastJournal(toast.journal, previews: previews.prefix(visibleCount), overflow: overflow,
                           success: success, animated: advancesChain)
        toast.icon.image = NSImage(systemSymbolName: success ? "checkmark.circle.fill" : "xmark.circle.fill", accessibilityDescription: success ? "Success" : "Failure")
        toast.icon.contentTintColor = success ? .systemGreen : .systemRed

        let width = min(Self.toastWidth, bounds.width - 48)
        let height = Self.toastSingleHeight + CGFloat(visibleCount - 1) * Self.toastRowHeight + overflowHeight
        let frame = NSRect(x: bounds.maxX - width - 24, y: bounds.minY + 24, width: width, height: height)
        if !isNew && !reduceMotion && sameScreen {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                toast.panel.animator().setFrame(frame, display: true)
            }
        } else {
            toast.panel.setFrame(frame, display: true)
        }

        if isNew {
            toast.panel.alphaValue = reduceMotion ? 1 : 0
            toast.panel.orderFrontRegardless()
            if !reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    toast.panel.animator().alphaValue = 1
                }
            }
        }
        if chainID != self.chainID { scheduleToastDismissal() }
    }

    private func updateToastJournal(
        _ journal: ToastJournal, previews: ArraySlice<String>, overflow: Int, success: Bool, animated: Bool
    ) {
        let rowHeight = Self.toastRowHeight
        let latestOffset = journal.rows.first?.view.layer?.presentation()?.transform.m42 ?? 0
        let lastVisible = journal.rows[previews.count - 1]
        let departing = journal.departing
        let hasDepartingRow = animated && overflow > 0 && !lastVisible.view.isHidden
        departing.label.stringValue = hasDepartingRow ? lastVisible.label.stringValue : ""
        departing.view.isHidden = !hasDepartingRow
        departing.view.layer?.removeAnimation(forKey: "push")

        let viewportBottom = Self.toastBottomInset + (overflow > 0 ? Self.toastOverflowHeight : 0)
        let viewportTop = journal.viewport.frame.maxY
        journal.viewport.frame.origin.y = viewportBottom
        journal.viewport.frame.size.height = max(0, viewportTop - viewportBottom)
        journal.overflow.isHidden = overflow == 0
        journal.overflow.stringValue = overflow > 0 ? "+\(overflow) more" : ""
        departing.view.frame.origin.y = journal.viewport.bounds.maxY - CGFloat(previews.count + 1) * rowHeight

        let slide = Self.toastRowSpring(from: rowHeight + latestOffset)
        for (index, row) in journal.rows.enumerated() {
            row.view.layer?.removeAnimation(forKey: "push")
            row.view.isHidden = index >= previews.count
            guard !row.view.isHidden else { continue }
            row.label.stringValue = previews[previews.startIndex + index]
            guard animated else { continue }
            if index == 0 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.16
                let arrival = CAAnimationGroup()
                arrival.animations = [fade, slide]
                arrival.duration = slide.duration
                row.view.layer?.add(arrival, forKey: "push")
            } else {
                row.view.layer?.add(slide, forKey: "push")
            }
        }
        journal.rows[0].label.textColor = success ? .labelColor : .secondaryLabelColor
        journal.rows[0].dot.contentTintColor = success ? .systemGreen : .systemRed
        if hasDepartingRow { departing.view.layer?.add(slide, forKey: "push") }
    }

    private func updateToastTitle(_ toast: CopyToast, copyCount: Int, animated: Bool) {
        let count = toast.count
        let rowHeight = count.viewport.bounds.height
        let currentOffset = count.current.layer?.presentation()?.transform.m42 ?? 0
        let outgoingOffset = count.outgoing.layer?.presentation()?.transform.m42 ?? 0
        let outgoingIsVisible = currentOffset < -rowHeight / 2 && !count.outgoing.stringValue.isEmpty
        let oldValue = outgoingIsVisible ? count.outgoing.stringValue : count.current.stringValue
        let oldOffset = outgoingIsVisible ? outgoingOffset : currentOffset
        count.current.layer?.removeAnimation(forKey: "roll")
        count.outgoing.layer?.removeAnimation(forKey: "roll")
        count.current.stringValue = copyCount > 0 ? String(copyCount) : ""
        count.outgoing.stringValue = animated ? oldValue : ""

        let width = ceil(count.current.intrinsicContentSize.width)
        count.viewport.setFrameSize(NSSize(width: width, height: rowHeight))
        for number in [count.current, count.outgoing] { number.frame = count.viewport.bounds }
        count.viewport.isHidden = copyCount == 0
        let start = count.viewport.frame.minX + (copyCount > 0 ? width + 4 : 0)
        var titleFrame = toast.title.frame
        titleFrame.size.width += titleFrame.minX - start
        titleFrame.origin.x = start
        toast.title.frame = titleFrame
        toast.title.stringValue = copyCount == 0 ? "No link found" : copyCount == 1 ? "link copied" : "links copied"
        toast.title.setAccessibilityLabel(copyCount > 0 ? "\(copyCount) \(toast.title.stringValue)" : toast.title.stringValue)

        guard animated, !oldValue.isEmpty else { return }
        for (label, from, to) in [
            (count.current, oldOffset - rowHeight, CGFloat.zero),
            (count.outgoing, oldOffset, rowHeight),
        ] {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = from
            slide.toValue = to
            slide.duration = 0.2
            let visible = CABasicAnimation(keyPath: "opacity")
            visible.fromValue = 1
            visible.toValue = 1
            visible.duration = slide.duration
            let roll = CAAnimationGroup()
            roll.animations = [slide, visible]
            roll.duration = slide.duration
            roll.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            label.layer?.add(roll, forKey: "roll")
        }
    }

    private static func toastRowSpring(from offset: CGFloat) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: "transform.translation.y")
        spring.stiffness = 1200
        spring.damping = 66
        spring.fromValue = offset
        spring.toValue = 0
        spring.duration = spring.settlingDuration
        return spring
    }

    private func makeToast() -> CopyToast {
        let width = Self.toastWidth
        let height = Self.toastSingleHeight
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        let icon = NSImageView(frame: NSRect(x: 14, y: height - 24, width: 14, height: 14))
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        icon.autoresizingMask = [.minYMargin]
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.frame = NSRect(x: 36, y: height - 27, width: width - 50, height: 18)
        label.autoresizingMask = [.width, .minYMargin]
        let missedLinkNotice = NSTextField(labelWithString: "No link found")
        missedLinkNotice.frame = NSRect(x: width - 110, y: height - 26, width: 96, height: 16)
        missedLinkNotice.alignment = .right
        missedLinkNotice.font = .systemFont(ofSize: 11, weight: .medium)
        missedLinkNotice.textColor = .systemRed
        missedLinkNotice.autoresizingMask = [.minXMargin, .minYMargin]
        let countViewport = NSView(frame: NSRect(x: label.frame.minX, y: label.frame.minY, width: 0, height: label.frame.height))
        countViewport.autoresizingMask = [.minYMargin]
        countViewport.wantsLayer = true
        countViewport.layer?.masksToBounds = true
        let outgoingCount = NSTextField(labelWithString: "")
        let currentCount = NSTextField(labelWithString: "")
        for number in [outgoingCount, currentCount] {
            number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            number.setAccessibilityElement(false)
            number.wantsLayer = true
            countViewport.addSubview(number)
        }
        outgoingCount.layer?.opacity = 0
        let count = ToastCount(viewport: countViewport, current: currentCount, outgoing: outgoingCount)

        let divider = NSBox(frame: NSRect(x: 14, y: height - 30, width: width - 28, height: 1))
        divider.boxType = .separator
        divider.autoresizingMask = [.width, .minYMargin]

        let journal = makeToastJournal(width: width)
        for subview in [icon, label, countViewport, missedLinkNotice, divider, journal.viewport, journal.overflow] {
            view.addSubview(subview)
        }
        panel.contentView = view
        return CopyToast(panel: panel, title: label, count: count, icon: icon,
                         missedLinkNotice: missedLinkNotice, journal: journal)
    }

    private func makeToastJournal(width: CGFloat) -> ToastJournal {
        let rowHeight = Self.toastRowHeight
        let viewport = NSView(frame: NSRect(x: 14, y: Self.toastBottomInset, width: width - 28, height: rowHeight))
        viewport.autoresizingMask = [.width, .height]
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        let rows = (0..<Self.toastMaximumRows).map { index in
            let frame = NSRect(x: 0, y: -CGFloat(index) * rowHeight, width: viewport.bounds.width, height: rowHeight)
            return makeToastRow(frame: frame)
        }
        let departing = makeToastRow(frame: rows.last!.view.frame.offsetBy(dx: 0, dy: -rowHeight))
        departing.label.setAccessibilityElement(false)
        viewport.addSubview(departing.view)
        for row in rows.reversed() { viewport.addSubview(row.view) }

        let overflow = NSTextField(labelWithString: "")
        overflow.frame = NSRect(x: 27, y: Self.toastBottomInset, width: width - 41, height: Self.toastOverflowHeight)
        overflow.autoresizingMask = [.width]
        overflow.font = .systemFont(ofSize: 11, weight: .medium)
        overflow.textColor = .secondaryLabelColor
        return ToastJournal(viewport: viewport, rows: rows, departing: departing, overflow: overflow)
    }

    private func makeToastRow(frame: NSRect) -> ToastRow {
        let dot = NSImageView(frame: NSRect(x: 0, y: (frame.height - 5) / 2, width: 5, height: 5))
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 5, weight: .medium)
        dot.contentTintColor = .tertiaryLabelColor
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.frame = NSRect(x: 13, y: (frame.height - 16) / 2, width: frame.width - 13, height: 16)
        label.autoresizingMask = [.width]
        let view = NSView(frame: frame)
        view.isHidden = true
        view.autoresizingMask = [.width, .minYMargin]
        view.wantsLayer = true
        view.addSubview(dot)
        view.addSubview(label)
        return ToastRow(view: view, label: label, dot: dot)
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
