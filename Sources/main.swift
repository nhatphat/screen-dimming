// ScreenDimmer — dims every window except the frontmost one (HazeOver-style).
//
// How it works: one borderless, click-through, semi-transparent black window per
// screen, kept at the normal window level and re-ordered so it sits *directly
// below* the frontmost window of the active app. Everything beneath it looks dimmed.
// Uses CGWindowList (no Accessibility / Screen Recording permission needed).

import AppKit
import ServiceManagement

// MARK: - Settings

enum Settings {
    private static let d = UserDefaults.standard
    static let maxOpacity = 0.9

    static var enabled: Bool {
        get { d.object(forKey: "enabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "enabled") }
    }
    static var opacity: Double {
        get { d.object(forKey: "opacity") as? Double ?? 0.5 }
        set { d.set(min(max(newValue, 0), maxOpacity), forKey: "opacity") }
    }
}

// MARK: - Overlay window

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true          // clicks pass through to the windows below
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = .normal
        // Every space, not in Mission Control / Cmd-` cycling; NOT in full-screen spaces.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func apply(opacity: Double) {
        backgroundColor = NSColor.black.withAlphaComponent(opacity)
    }
}

// MARK: - Dimmer engine

@MainActor
final class Dimmer {
    private var overlays: [OverlayWindow] = []
    private var timer: Timer?
    private var lastFrontWindowID: CGWindowID?
    private let myPID = ProcessInfo.processInfo.processIdentifier

    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        rebuildOverlays()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(forceUpdate), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        ws.addObserver(self, selector: #selector(forceUpdate), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Catches window switches inside the same app (Cmd-`, clicking another window).
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(force: false) }
        }
        update(force: true)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate(); timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        lastFrontWindowID = nil
    }

    func setOpacity(_ value: Double) {
        overlays.forEach { $0.apply(opacity: value) }
    }

    @objc private func screensChanged() { rebuildOverlays(); update(force: true) }
    @objc private func forceUpdate() {
        // Activation raises the app's windows asynchronously; re-check shortly after too.
        update(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.update(force: true) }
    }

    private func rebuildOverlays() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = NSScreen.screens.map {
            let w = OverlayWindow(screen: $0)
            w.apply(opacity: Settings.opacity)
            return w
        }
        lastFrontWindowID = nil
    }

    private func update(force: Bool) {
        guard isRunning else { return }
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        if app.processIdentifier == myPID { return }   // keep current state

        let front = frontWindowID(of: app.processIdentifier)
        if !force && front == lastFrontWindowID { return }
        lastFrontWindowID = front

        guard let wid = front else {
            // Active app has no visible window (e.g. clicked the desktop) → don't dim.
            overlays.forEach { $0.orderOut(nil) }
            return
        }
        for o in overlays {
            o.order(.below, relativeTo: Int(wid))
        }
    }

    /// Topmost on-screen, normal-level window owned by `pid`.
    private func frontWindowID(of pid: pid_t) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {   // ordered front-to-back
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) > 40, (b["Height"] ?? 0) > 40,
                  let num = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            return num
        }
        return nil
    }
}

// MARK: - App / menu bar

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let dimmer = Dimmer()
    private var statusItem: NSStatusItem!
    private let toggleItem = NSMenuItem(title: "Dim Inactive Windows", action: #selector(toggle), keyEquivalent: "")
    private let valueItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var slider: NSSlider!

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        if Settings.enabled { dimmer.start() }
        refreshUI()
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self

        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        valueItem.isEnabled = false
        menu.addItem(valueItem)

        slider = NSSlider(value: Settings.opacity * 100, minValue: 0, maxValue: Settings.maxOpacity * 100,
                          target: self, action: #selector(sliderChanged(_:)))
        slider.isContinuous = true
        slider.frame = NSRect(x: 18, y: 4, width: 200, height: 24)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 236, height: 32))
        container.addSubview(slider)
        let sliderItem = NSMenuItem()
        sliderItem.view = container
        menu.addItem(sliderItem)

        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem(title: "Quit ScreenDimmer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func refreshUI() {
        let on = dimmer.isRunning
        toggleItem.state = on ? .on : .off
        valueItem.title = "Intensity: \(Int((Settings.opacity * 100).rounded()))%"
        slider?.doubleValue = Settings.opacity * 100
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let img = NSImage(systemSymbolName: on ? "moon.fill" : "moon", accessibilityDescription: "ScreenDimmer")
        img?.isTemplate = true
        statusItem.button?.image = img
    }

    func menuWillOpen(_ menu: NSMenu) { refreshUI() }

    // MARK: actions

    @objc private func toggle() { setEnabled(!dimmer.isRunning) }

    private func setEnabled(_ on: Bool) {
        Settings.enabled = on
        on ? dimmer.start() : dimmer.stop()
        refreshUI()
    }


    @objc private func sliderChanged(_ s: NSSlider) {
        Settings.opacity = (s.doubleValue / 100 * 100).rounded() / 100
        dimmer.setOpacity(Settings.opacity)
        valueItem.title = "Intensity: \(Int((Settings.opacity * 100).rounded()))%"
    }

    @objc private func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Launch at Login"
            a.informativeText = "\(error.localizedDescription)\n\nTip: keep the app in ~/Applications or /Applications."
            a.runModal()
        }
        refreshUI()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu-bar only, no Dock icon
    app.run()
}
