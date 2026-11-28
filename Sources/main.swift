// ScreenDimmer — dims every window except the frontmost one (HazeOver-style).
//
// How it works: one borderless, click-through, semi-transparent black window per
// screen, kept at the normal window level and re-ordered so it sits *directly
// below* the frontmost window of the active app. Everything beneath it looks dimmed.
// Uses CGWindowList (no Accessibility / Screen Recording permission needed).

import AppKit
import ServiceManagement
import os

private let log = Logger(subsystem: "local.screendimmer", category: "dimmer")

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
        // Every Space; hidden in Mission Control; not in Cmd-` cycling or full-screen Spaces.
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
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
    /// What the overlays should currently look like; re-applied only when it changes.
    private struct State: Equatable {
        var anchor: CGWindowID?        // overlays sit directly below this window
        var hiddenScreens: Set<Int>    // indices of screens taken over by a full-screen window
        var currentAnchorVisible: Bool // is the window we're anchored to still on screen?
    }

    private var overlays: [(window: OverlayWindow, cgFrame: CGRect)] = []
    private var timer: Timer?
    private var lastState: State?
    private var currentAnchor: CGWindowID?   // window the overlays are ordered below right now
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

        // Catches window switches inside the same app (Cmd-`, clicking another window)
        // and windows entering/leaving full screen.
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
        overlays.forEach { $0.window.orderOut(nil) }
        overlays.removeAll()
        lastState = nil
        currentAnchor = nil
    }

    func setOpacity(_ value: Double) {
        overlays.forEach { $0.window.apply(opacity: value) }
    }

    @objc private func screensChanged() { rebuildOverlays(); update(force: true) }
    @objc private func forceUpdate() {
        // Activation / Space switches settle asynchronously; re-check shortly after too.
        update(force: true)
        for delay in [0.08, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.update(force: true) }
        }
    }

    private func rebuildOverlays() {
        overlays.forEach { $0.window.orderOut(nil) }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        overlays = NSScreen.screens.map { screen in
            let w = OverlayWindow(screen: screen)
            w.apply(opacity: Settings.opacity)
            // CGWindowList uses top-left origin coordinates relative to the primary screen.
            let f = screen.frame
            let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
            return (w, cg)
        }
        lastState = nil
        currentAnchor = nil
    }

    private func update(force: Bool) {
        guard isRunning else { return }
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        if app.processIdentifier == myPID { return }   // keep current state

        let state = computeState(for: app.processIdentifier)
        if !force && state == lastState { return }
        lastState = state
        log.notice("""
            apply: app=\(app.bundleIdentifier ?? "?", privacy: .public) \
            anchor=\(state.anchor.map(String.init) ?? "nil", privacy: .public) \
            hidden=\(state.hiddenScreens.sorted().description, privacy: .public) \
            currentVisible=\(state.currentAnchorVisible, privacy: .public)
            """)

        // Full-screen Spaces are never dimmed, whatever app macOS reports as active.
        for i in state.hiddenScreens { overlays[i].window.orderOut(nil) }

        guard let anchor = state.anchor else {
            // The active app has no window on this Space.
            // • Launchers / menu-bar popovers (Raycast, Spotlight…) over the window we're
            //   anchored to → keep the current state, avoiding a flash.
            // • Desktop clicked (Finder), or we moved to another Space so the anchor is gone
            //   → nothing here is active, so don't dim anything.
            if app.bundleIdentifier == "com.apple.finder" || !state.currentAnchorVisible {
                overlays.forEach { $0.window.orderOut(nil) }
                currentAnchor = nil
            }
            return
        }
        currentAnchor = anchor
        for (i, o) in overlays.enumerated() where !state.hiddenScreens.contains(i) {
            o.window.order(.below, relativeTo: Int(anchor))
        }
    }

    private struct WinInfo { let id: CGWindowID; let pid: pid_t; let bounds: CGRect }

    private func computeState(for pid: pid_t) -> State {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else {
            return State(anchor: nil, hiddenScreens: [], currentAnchorVisible: false)
        }
        // Normal-level, visible windows, ordered front-to-back (our own overlays excluded).
        let wins: [WinInfo] = raw.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let p = info[kCGWindowOwnerPID as String] as? pid_t, p != myPID,
                  let num = info[kCGWindowNumber as String] as? CGWindowID,
                  let bd = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bd)
            else { return nil }
            return WinInfo(id: num, pid: p, bounds: rect)
        }

        let currentVisible = currentAnchor.map { a in wins.contains { $0.id == a } } ?? false

        // A screen fully covered by any window is a full-screen Space → leave it alone.
        // (Checked for every app: after Mission Control / Space switches the "active app"
        // can still be the one from the previous Space.)
        var hidden = Set<Int>()
        for (i, o) in overlays.enumerated()
        where wins.contains(where: { $0.bounds.insetBy(dx: -2, dy: -2).contains(o.cgFrame) }) {
            hidden.insert(i)
        }

        // Front-most real window of the active app.
        guard var idx = wins.firstIndex(where: { $0.pid == pid && $0.bounds.width > 40 && $0.bounds.height > 40 }) else {
            return State(anchor: nil, hiddenScreens: hidden, currentAnchorVisible: currentVisible)
        }
        // Walk down through windows of the same app that enclose it (full-screen toolbar strip,
        // sheets, child windows) so the overlay goes below the whole window, not between its parts.
        while idx + 1 < wins.count,
              wins[idx + 1].pid == pid,
              wins[idx + 1].bounds.insetBy(dx: -2, dy: -2).contains(wins[idx].bounds) {
            idx += 1
        }
        return State(anchor: wins[idx].id, hiddenScreens: hidden, currentAnchorVisible: currentVisible)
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
