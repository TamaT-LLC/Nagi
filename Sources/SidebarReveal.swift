import CoreGraphics
import Foundation

struct SidebarReveal: Equatable {
    static let sidebarWidth: CGFloat = 268
    static let edgeTriggerWidth: CGFloat = 10
    static let shadowMargin: CGFloat = 40
    static let showDelay: TimeInterval = 0.06
    static let hideDelay: TimeInterval = 0.16

    enum PendingTimer: Equatable {
        case none
        case show
        case hide
    }

    private(set) var docked: Bool
    private(set) var peeking = false
    private(set) var pendingTimer: PendingTimer = .none
    private(set) var suppressedEdge = false
    private(set) var blocked = false
    private(set) var windowActive = true
    private(set) var menuTracking = false
    private(set) var draggingInSidebar = false

    init(docked: Bool = true) {
        self.docked = docked
    }

    private func containsPoint(_ point: CGPoint, in bounds: CGRect) -> Bool {
        !bounds.isEmpty && point.x >= bounds.minX && point.x <= bounds.maxX
            && point.y >= bounds.minY && point.y <= bounds.maxY
    }

    private func isInEdgeTrigger(_ point: CGPoint, in bounds: CGRect) -> Bool {
        containsPoint(point, in: bounds) && point.x <= bounds.minX + Self.edgeTriggerWidth
    }

    private func isInSidebar(_ point: CGPoint, in bounds: CGRect) -> Bool {
        containsPoint(point, in: bounds) && point.x <= bounds.minX + Self.sidebarWidth
    }

    mutating func setDocked(_ value: Bool, pointer: CGPoint? = nil, in bounds: CGRect = .zero) {
        guard docked != value else { return }
        docked = value
        peeking = false
        pendingTimer = .none
        draggingInSidebar = false
        if docked {
            suppressedEdge = false
        } else if let pointer {
            suppressedEdge = isInEdgeTrigger(pointer, in: bounds)
        } else {
            suppressedEdge = false
        }
    }

    mutating func setBlocked(_ value: Bool) {
        guard blocked != value else { return }
        blocked = value
        if blocked {
            peeking = false
            pendingTimer = .none
            draggingInSidebar = false
        }
    }

    mutating func setWindowActive(_ active: Bool, pointer: CGPoint? = nil, in bounds: CGRect = .zero) {
        if suppressedEdge, let pointer, !isInEdgeTrigger(pointer, in: bounds) {
            suppressedEdge = false
        }
        guard windowActive != active else { return }
        windowActive = active
        if !windowActive && !menuTracking {
            peeking = false
            pendingTimer = .none
            draggingInSidebar = false
        }
    }

    mutating func setMenuTracking(_ tracking: Bool, pointer: CGPoint? = nil, in bounds: CGRect = .zero) {
        guard menuTracking != tracking else { return }
        menuTracking = tracking
        if tracking {
            pendingTimer = .none
            return
        }
        if docked || blocked || !windowActive {
            peeking = false
            pendingTimer = .none
            draggingInSidebar = false
            return
        }
        if let pointer {
            pointerMoved(to: pointer, in: bounds, buttonsPressed: false)
        }
    }

    mutating func pointerMoved(to point: CGPoint, in bounds: CGRect, buttonsPressed: Bool) {
        if draggingInSidebar && !buttonsPressed {
            draggingInSidebar = false
        }
        guard !docked, !blocked, windowActive else {
            if !menuTracking {
                peeking = false
                pendingTimer = .none
            }
            return
        }
        guard !menuTracking else { return }

        let insideWindow = containsPoint(point, in: bounds)
        if suppressedEdge {
            if !insideWindow || point.x > bounds.minX + Self.edgeTriggerWidth {
                suppressedEdge = false
            } else {
                pendingTimer = .none
                return
            }
        }

        if !peeking {
            if !buttonsPressed && isInEdgeTrigger(point, in: bounds) {
                if pendingTimer != .show { pendingTimer = .show }
            } else if pendingTimer == .show {
                pendingTimer = .none
            }
            return
        }

        if draggingInSidebar {
            pendingTimer = .none
            return
        }
        if isInSidebar(point, in: bounds) {
            pendingTimer = .none
        } else if pendingTimer != .hide {
            pendingTimer = .hide
        }
    }

    mutating func clearEdgeSuppression() {
        suppressedEdge = false
    }

    mutating func pointerExitedWindow(buttonsPressed: Bool = false) {
        suppressedEdge = false
        if draggingInSidebar && !buttonsPressed {
            draggingInSidebar = false
        }
        guard !docked, !menuTracking else { return }
        if !peeking {
            pendingTimer = .none
        } else if !draggingInSidebar {
            pendingTimer = .hide
        }
    }

    mutating func pointerDown(at point: CGPoint, in bounds: CGRect, isPrimary: Bool) {
        guard !docked, !blocked else { return }
        if !peeking {
            pendingTimer = .none
            return
        }
        if isInSidebar(point, in: bounds) {
            if isPrimary { draggingInSidebar = true }
            pendingTimer = .none
        } else if !menuTracking {
            peeking = false
            pendingTimer = .none
            draggingInSidebar = false
        }
    }

    mutating func pointerUp(
        at point: CGPoint, in bounds: CGRect, isPrimary: Bool = true, buttonsPressed: Bool = false
    ) {
        if isPrimary || !buttonsPressed {
            draggingInSidebar = false
        }
        guard !docked, !blocked, windowActive, !menuTracking, peeking else { return }
        pointerMoved(to: point, in: bounds, buttonsPressed: buttonsPressed)
    }

    mutating func dismissPeek(pointer: CGPoint? = nil, in bounds: CGRect = .zero) {
        peeking = false
        pendingTimer = .none
        draggingInSidebar = false
        if let pointer {
            suppressedEdge = isInEdgeTrigger(pointer, in: bounds)
        }
    }

    mutating func fireTimer() {
        let current = pendingTimer
        pendingTimer = .none
        switch current {
        case .show:
            if !docked && !blocked && windowActive && !menuTracking && !suppressedEdge {
                peeking = true
            }
        case .hide:
            if !docked && !menuTracking && !draggingInSidebar {
                peeking = false
            }
        case .none:
            break
        }
    }
}
