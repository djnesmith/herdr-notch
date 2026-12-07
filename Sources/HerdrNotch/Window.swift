import AppKit
import Combine
import SwiftUI

// The borderless window that carries the notch, and the pointer tracking that opens and closes it.

// MARK: - Window

/// Where the pointer counts, in screen points. Only the hardware notch opens the panel, and the menu
/// bar beside the notch keeps its clicks while the panel is open.
struct Zones {
    let screen: NSRect
    let geo: Geometry

    func top(_ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: screen.midX - w / 2, y: screen.maxY - h, width: w, height: h) }
    var notch: NSRect { top(geo.notchWidth, geo.notchHeight) }
    /// The column between the notch and the floating panel, so the pointer can travel down into it.
    var bridge: NSRect { top(geo.notchWidth, geo.detach) }
    /// The "needs you" strip, in the open panel's place below the menu bar.
    func strip(_ size: CGSize) -> NSRect { panel(width: size.width, height: size.height) }
    /// The open panel, which floats below the menu bar.
    func panel(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(x: screen.midX - width / 2, y: screen.maxY - geo.detach - height, width: width, height: height)
    }
}

/// Fork: when the 40 Hz pointer timer may stop with the pointer off the notch (upstream 7812838). The "needs you"
/// strip (#5) runs on that timer, so a strip wakes it and it never stops while one shows.
enum PointerTimer {
    static func wakes(strip: [Agent]) -> Bool { !strip.isEmpty }
    static func rests(windowLarge: Bool, strip: [Agent]) -> Bool { !windowLarge && strip.isEmpty }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    var panel: Panel!
    var geo = Geometry(notchWidth: 190, notchHeight: 32)
    var screen: NSScreen!
    var windowLarge = false
    var leftAt: Date?          // when the pointer left the open panel
    var enteredAt: Date?       // when the pointer entered the closed notch
    var closedAt: Date?        // when the panel started closing
    var armed = true           // false after a click-through, until the pointer leaves the notch
    let pinned = ProcessInfo.processInfo.environment["HERDR_NOTCH_OPEN"] != nil   // testing: stay open
    var hasNotch = false
    var mark: Panel!           // fork: the mark left of the notch
    let markView = LeftMarkView()

    func applicationDidFinishLaunching(_ n: Notification) {
        layoutForScreen()
        panel = Panel(contentRect: smallFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: RootView(store: store, geo: geo))
        panel.orderFrontRegardless()
        store.start()
        mark = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        mark.isOpaque = false
        mark.backgroundColor = .clear
        mark.hasShadow = false
        mark.level = panel.level
        mark.collectionBehavior = panel.collectionBehavior
        mark.isMovable = false
        mark.hidesOnDeactivate = false
        mark.contentView = markView
        markView.onClick = { [weak self] in self?.open() }
        let c = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.markTick() }
        RunLoop.main.add(c, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.markTick() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.markTick() }
        markTick()
        // The pointer is checked 40 times a second only while it is on the notch or the panel is open or closing.
        // The rest of the time the timer is off, and any pointer movement onto the notch turns it back on.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in self?.pointerMoved() }
        NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] e in self?.pointerMoved(); return e }
        stripWatch = store.$strip.sink { [weak self] in if PointerTimer.wakes(strip: $0) { self?.wake() } }
        wake()
        if pinned { open() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.layoutForScreen()
            self.panel.contentView = NSHostingView(rootView: RootView(store: self.store, geo: self.geo))
            self.panel.setFrame(self.windowLarge ? self.largeFrame : self.smallFrame, display: true)
            self.markTick()
        }
    }

    func layoutForScreen() {
        screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let top = screen.safeAreaInsets.top
        hasNotch = top > 0 && screen.auxiliaryTopLeftArea != nil && screen.auxiliaryTopRightArea != nil
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            geo = Geometry(notchWidth: screen.frame.width - l.width - r.width, notchHeight: top)
        } else {
            geo = Geometry(notchWidth: 150, notchHeight: max(24, screen.frame.maxY - screen.visibleFrame.maxY))
        }
    }

    func topRect(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }
    /// The window while closed: the hardware notch only (fork: nothing is drawn over the menu bar).
    var smallFrame: NSRect { topRect(width: geo.notchWidth, height: geo.notchHeight) }
    /// The window while open: the panel, a detail card's width on each side so the panel stays centred, and shadow room.
    var largeFrame: NSRect {
        topRect(width: Geometry.traceWidth + 2 * (Geometry.cardGap + Geometry.cardWidth + Geometry.margin),
                height: geo.detach + Geometry.maxPanelHeight + Geometry.margin)
    }
    /// Where the detail card sits, including the gap back to the panel so the pointer can cross it.
    var cardRect: NSRect {
        NSRect(x: screen.frame.midX + store.panelWidth / 2, y: screen.frame.maxY - geo.detach - store.cardHeight,
               width: Geometry.cardGap + Geometry.cardWidth, height: store.cardHeight)
    }

    var timer: Timer?

    var stripWatch: AnyCancellable?

    /// Fork: the hardware notch only (#3), where the pointer opens the panel.
    var notchRect: NSRect { Zones(screen: screen.frame, geo: geo).notch }

    func wake() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func rest() { timer?.invalidate(); timer = nil }

    func pointerMoved() {
        if timer == nil, notchRect.contains(NSEvent.mouseLocation) { wake() }
    }

    func open() {
        wake()
        closedAt = nil; leftAt = nil
        store.announcement = nil
        store.strip = []
        windowLarge = true
        mark.orderOut(nil)
        panel.setFrame(largeFrame, display: true)
        panel.ignoresMouseEvents = false
        store.poll()
        DispatchQueue.main.async { self.store.expanded = true }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Fork: show the mark left of the notch, unless the menu bar is hidden (full screen), the panel is open or
    /// the screen has no notch. Its color follows the agents.
    func markTick() {
        guard let frame = LeftMark.rect(screen: screen.frame, geo: geo, hasNotch: hasNotch) else { mark.orderOut(nil); return }
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let hidden = LeftMark.menuBarHidden(windows: windows, display: CGDisplayBounds(id),
                                        alwaysHide: UserDefaults.standard.bool(forKey: "_HIHideMenuBar"))
        let look = LeftMark.look(store.counts)
        if look.color != markView.look.color || look.count != markView.look.count { markView.look = look }
        if hidden || store.expanded { mark.orderOut(nil); return }
        if mark.frame != frame { mark.setFrame(frame, display: true) }
        if !mark.isVisible { mark.orderFrontRegardless() }
    }

    func tick() {
        let m = NSEvent.mouseLocation
        let z = Zones(screen: screen.frame, geo: geo)
        let notch = z.notch

        if store.expanded {
            if pinned { return }
            let body = z.panel(width: store.panelWidth, height: store.panelHeight(geo))
            let onCard = store.hoveredID != nil && cardRect.insetBy(dx: -6, dy: -10).contains(m)
            let inside = body.insetBy(dx: -14, dy: -8).contains(m) || z.bridge.contains(m) || onCard
            // Clicks outside the drawn shapes go to whatever is underneath, including the menu bar beside the notch.
            panel.ignoresMouseEvents = !(body.contains(m) || z.bridge.contains(m) || onCard)
            if inside || NSEvent.pressedMouseButtons != 0 { leftAt = nil; return }
            if leftAt == nil { leftAt = Date() }
            if Date().timeIntervalSince(leftAt!) > 0.28 { leftAt = nil; store.expanded = false }
            return
        }

        if windowLarge {                       // closing: let the animation finish, then give the screen back
            if closedAt == nil {
                closedAt = Date(); panel.ignoresMouseEvents = true; armed = !notch.contains(m)
                store.clearHover()
                store.markLooked()
            }
            if Date().timeIntervalSince(closedAt!) > 0.45 {
                windowLarge = false; closedAt = nil
                panel.setFrame(smallFrame, display: true)
                markTick()
            }
        }

        if stripTick(m, z) { return }
        if !notch.contains(m) {
            armed = true; enteredAt = nil
            if PointerTimer.rests(windowLarge: windowLarge, strip: store.strip) { rest() }   // nothing to watch until it moves back
            return
        }
        guard armed, NSEvent.pressedMouseButtons == 0 else { return }
        if enteredAt == nil { enteredAt = Date() }
        if Date().timeIntervalSince(enteredAt!) > 0.07 { enteredAt = nil; open() }   // a short dwell, so passing over doesn't open it
    }

    /// Fork: while the "needs you" strip shows, the window is large enough to hold it, and takes clicks only
    /// on the strip itself. It goes after a few seconds, but not while the pointer is on it.
    /// Returns true while the strip shows and the pointer is on it, so resting there doesn't open the panel.
    func stripTick(_ m: NSPoint, _ z: Zones) -> Bool {
        guard !windowLarge else { return false }
        let rect = z.strip(Strip.size(store.strip))
        let on = !store.strip.isEmpty && rect.contains(m)
        if !on, Date() > store.stripUntil { store.strip = [] }
        if store.strip.isEmpty {                   // gone (timed out, or a click jumped): back to the notch only
            if panel.frame != smallFrame { panel.ignoresMouseEvents = true; panel.setFrame(smallFrame, display: true) }
            return false
        }
        if panel.frame != largeFrame { panel.setFrame(largeFrame, display: true) }
        panel.ignoresMouseEvents = !on
        return on
    }
}
