import Combine
import SwiftUI

struct FloatingSidebarView: View {
    let browser: Browser
    @ObservedObject var peek: SidebarPeekState

    var body: some View {
        ZStack(alignment: .leading) {
            if peek.isVisible {
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: 0, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 12, topTrailingRadius: 12,
                    style: .continuous
                )
                Sidebar(browser: browser, floating: true)
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .shadow(color: .black.opacity(0.32), radius: 16, x: 6, y: 0)
                    .transition(.offset(x: -(SidebarReveal.sidebarWidth + SidebarReveal.shadowMargin)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea()
        .disabled(peek.isBusy)
        .animation(
            (peek.isDocked || peek.isFullScreen) ? nil : .easeOut(duration: 0.2),
            value: peek.isVisible
        )
    }
}

final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    var isInteractive: () -> Bool = { false }
    var interactiveWidth: CGFloat = SidebarReveal.sidebarWidth

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive() else { return nil }
        let local = convert(point, from: superview)
        guard local.x >= 0, local.x <= interactiveWidth, bounds.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

final class BrowserHostView: NSView {
    let mainView: NSView
    let overlayView: NSView
    var onMouseExited: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    init(mainView: NSView, overlayView: NSView) {
        self.mainView = mainView
        self.overlayView = overlayView
        super.init(frame: .zero)
        wantsLayer = true
        mainView.autoresizingMask = [.width, .height]
        addSubview(mainView)
        addSubview(overlayView, positioned: .above, relativeTo: mainView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if mainView.frame != bounds {
            mainView.frame = bounds
        }
        let overlayWidth = min(bounds.width, SidebarReveal.sidebarWidth + SidebarReveal.shadowMargin)
        let overlayFrame = NSRect(x: 0, y: 0, width: overlayWidth, height: bounds.height)
        if overlayView.frame != overlayFrame {
            overlayView.frame = overlayFrame
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === trackingArea else { return }
        onMouseExited?()
    }
}

@MainActor
final class SidebarHoverController {
    private weak var window: NSWindow?
    private weak var hostView: BrowserHostView?
    private let browser: Browser
    private var reveal: SidebarReveal
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var timerWorkItem: DispatchWorkItem?
    private var scheduledTimer: SidebarReveal.PendingTimer = .none
    private var hasPanel = false
    private var isBusy = false
    private var isFullScreen = false
    private var liveResizing = false
    private var menuTrackingDepth = 0

    init(window: NSWindow, hostView: BrowserHostView, browser: Browser) {
        self.window = window
        self.hostView = hostView
        self.browser = browser
        self.reveal = SidebarReveal(docked: browser.sidebar)
        self.hasPanel = browser.panel != nil
        self.isBusy = browser.busy
        self.isFullScreen = browser.fullScreen
        self.reveal.setWindowActive(window.isKeyWindow)
        self.reveal.setBlocked(computeBlocked())

        hostView.onMouseExited = { [weak self] in
            self?.handleMouseExited()
        }
        browser.onSidebarDockedChanged = { [weak self] docked in
            self?.handleDockedChanged(docked)
        }
        browser.onSidebarDismissRequest = { [weak self] in
            self?.dismissPeek()
        }

        Publishers.CombineLatest3(browser.$panel, browser.$busy, browser.$fullScreenID)
            .sink { [weak self] panel, busy, fullScreenID in
                guard let self else { return }
                self.hasPanel = panel != nil
                self.isBusy = busy
                self.isFullScreen = fullScreenID != nil
                self.reveal.setBlocked(self.computeBlocked())
                self.sync()
            }
            .store(in: &cancellables)

        browser.$homeRequest
            .dropFirst()
            .sink { [weak self] _ in self?.dismissPeek() }
            .store(in: &cancellables)

        browser.$locationRequest
            .dropFirst()
            .sink { [weak self] _ in self?.dismissPeek() }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        let observe: (Notification.Name, Any?, @escaping () -> Void) -> Void = {
            [weak self] name, object, handler in
            guard let self else { return }
            let token = center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated(handler)
            }
            self.observers.append(token)
        }

        observe(NSWindow.didBecomeKeyNotification, window) { [weak self] in self?.refreshWindowState() }
        observe(NSWindow.didResignKeyNotification, window) { [weak self] in self?.refreshWindowState() }
        observe(NSApplication.didBecomeActiveNotification, NSApp) { [weak self] in self?.refreshWindowState() }
        observe(NSApplication.didResignActiveNotification, NSApp) { [weak self] in self?.refreshWindowState() }
        observe(NSWindow.willStartLiveResizeNotification, window) { [weak self] in
            guard let self else { return }
            self.liveResizing = true
            self.reveal.setBlocked(self.computeBlocked())
            self.sync()
        }
        observe(NSWindow.didEndLiveResizeNotification, window) { [weak self] in
            guard let self else { return }
            self.liveResizing = false
            self.reveal.setBlocked(self.computeBlocked())
            self.sync()
        }
        observe(NSWindow.willBeginSheetNotification, window) { [weak self] in
            guard let self else { return }
            self.reveal.setBlocked(true)
            self.sync()
        }
        observe(NSWindow.didEndSheetNotification, window) { [weak self] in
            guard let self else { return }
            self.refreshWindowState()
        }
        observe(NSMenu.didBeginTrackingNotification, nil) { [weak self] in
            guard let self else { return }
            self.menuTrackingDepth += 1
            self.reveal.setMenuTracking(true)
            self.sync()
        }
        observe(NSMenu.didEndTrackingNotification, nil) { [weak self] in
            guard let self else { return }
            self.menuTrackingDepth = max(0, self.menuTrackingDepth - 1)
            if self.menuTrackingDepth == 0 {
                let bounds = self.currentBounds()
                let pointer = self.currentPointer()
                if let window = self.window {
                    self.reveal.setWindowActive(window.isKeyWindow && NSApp.isActive, pointer: pointer, in: bounds)
                }
                self.reveal.setBlocked(self.computeBlocked())
                self.reveal.setMenuTracking(false, pointer: pointer, in: bounds)
                self.sync()
            }
        }

        updateEventMonitoring()
    }

    func refreshState() {
        refreshWindowState()
    }

    func stop() {
        timerWorkItem?.cancel()
        timerWorkItem = nil
        scheduledTimer = .none
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        window?.acceptsMouseMovedEvents = false
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        cancellables.removeAll()
        hostView?.onMouseExited = nil
        browser.onSidebarDockedChanged = nil
        browser.onSidebarDismissRequest = nil
    }

    private func updateEventMonitoring() {
        let shouldMonitor = !reveal.docked
        window?.acceptsMouseMovedEvents = shouldMonitor
        if shouldMonitor {
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [
                    .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                    .leftMouseDown, .rightMouseDown, .otherMouseDown,
                    .leftMouseUp, .rightMouseUp, .otherMouseUp,
                ]
            ) { [weak self] event in
                self?.handleEvent(event)
                return event
            }
        } else if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func computeBlocked() -> Bool {
        hasPanel || isBusy || isFullScreen || liveResizing || window?.attachedSheet != nil
    }

    private func currentBounds() -> CGRect {
        hostView?.bounds ?? .zero
    }

    private func currentPointer() -> CGPoint? {
        guard let window, let hostView else { return nil }
        return hostView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }

    private func refreshWindowState() {
        guard let window else { return }
        reveal.setWindowActive(
            window.isKeyWindow && NSApp.isActive, pointer: currentPointer(), in: currentBounds())
        reveal.setBlocked(computeBlocked())
        sync()
    }

    private func handleDockedChanged(_ docked: Bool) {
        reveal.setDocked(docked, pointer: currentPointer(), in: currentBounds())
        updateEventMonitoring()
        sync()
    }

    private func dismissPeek() {
        reveal.dismissPeek(pointer: currentPointer(), in: currentBounds())
        sync()
    }

    private func handleMouseExited() {
        guard !reveal.docked else { return }
        let bounds = currentBounds()
        let buttonsPressed = NSEvent.pressedMouseButtons != 0
        reveal.clearEdgeSuppression()
        if let point = currentPointer(), !bounds.isEmpty,
            point.x >= bounds.minX, point.x <= bounds.maxX,
            point.y >= bounds.minY, point.y <= bounds.maxY
        {
            if let window {
                reveal.setWindowActive(window.isKeyWindow && NSApp.isActive, pointer: point, in: bounds)
            }
            reveal.setBlocked(computeBlocked())
            reveal.pointerMoved(to: point, in: bounds, buttonsPressed: buttonsPressed)
        } else {
            reveal.pointerExitedWindow(buttonsPressed: buttonsPressed)
        }
        sync()
    }

    private func handleEvent(_ event: NSEvent) {
        guard let window, let hostView else { return }
        let bounds = hostView.bounds
        let buttonsPressed = NSEvent.pressedMouseButtons != 0

        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if event.window === window {
                let point = hostView.convert(event.locationInWindow, from: nil)
                reveal.setWindowActive(window.isKeyWindow && NSApp.isActive, pointer: point, in: bounds)
                reveal.setBlocked(computeBlocked())
                reveal.pointerMoved(to: point, in: bounds, buttonsPressed: buttonsPressed)
            } else if !reveal.menuTracking {
                reveal.pointerExitedWindow(buttonsPressed: buttonsPressed)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if event.window === window {
                reveal.setBlocked(computeBlocked())
                let point = hostView.convert(event.locationInWindow, from: nil)
                reveal.pointerDown(at: point, in: bounds, isPrimary: event.type == .leftMouseDown)
            } else if reveal.peeking && !reveal.menuTracking {
                reveal.pointerDown(at: CGPoint(x: -1, y: -1), in: bounds, isPrimary: false)
            }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let point: CGPoint
            if event.window === window {
                point = hostView.convert(event.locationInWindow, from: nil)
            } else {
                let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                point = hostView.convert(windowPoint, from: nil)
            }
            reveal.pointerUp(
                at: point, in: bounds, isPrimary: event.type == .leftMouseUp, buttonsPressed: buttonsPressed)
        default:
            break
        }
        sync()
    }

    private func sync() {
        if browser.isSidebarPeeking != reveal.peeking {
            browser.setSidebarPeeking(reveal.peeking)
        }
        reconcileTimer()
    }

    private func reconcileTimer() {
        if scheduledTimer == reveal.pendingTimer { return }
        timerWorkItem?.cancel()
        timerWorkItem = nil
        scheduledTimer = reveal.pendingTimer
        let delay: TimeInterval
        switch reveal.pendingTimer {
        case .none:
            return
        case .show:
            delay = SidebarReveal.showDelay
        case .hide:
            delay = SidebarReveal.hideDelay
        }
        let expected = reveal.pendingTimer
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.scheduledTimer == expected else { return }
            self.timerWorkItem = nil
            self.scheduledTimer = .none
            self.reveal.fireTimer()
            self.sync()
        }
        timerWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
