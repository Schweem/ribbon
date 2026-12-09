// Runtime bridge to Apple's private DFRFoundation Touch Bar APIs.
// Uses dlopen/dlsym and Objective-C runtime selectors so no private framework linking is required.

import AppKit

@MainActor
enum PrivateTB {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static var available: Bool {
        classIMP(NSTouchBar.self, "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:") != nil
    }

    static func setControlStripPresence(_ id: String, _ on: Bool) {
        guard let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias Fn = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(sym, to: Fn.self)(id as CFString, on)
    }

    /// Presents a system-modal Touch Bar.
    /// `placement: 1` omits the system close (`×`) button so the bar stays persistent.
    static func present(_ bar: NSTouchBar, placement: Int = 1, trayId: String) {
        let sel = "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:"
        guard let imp = classIMP(NSTouchBar.self, sel) else { return }
        typealias Fn = @convention(c) (AnyClass, Selector, NSTouchBar, Int, NSString) -> Void
        unsafeBitCast(imp, to: Fn.self)(NSTouchBar.self, NSSelectorFromString(sel), bar, placement, trayId as NSString)
    }

    static func dismiss(_ bar: NSTouchBar) {
        call1(NSTouchBar.self, "dismissSystemModalTouchBar:", bar)
    }

    static func addTrayItem(_ item: NSTouchBarItem) {
        call1(NSTouchBarItem.self, "addSystemTrayItem:", item)
    }

    static func removeTrayItem(_ item: NSTouchBarItem) {
        call1(NSTouchBarItem.self, "removeSystemTrayItem:", item)
    }

    private static func classIMP(_ cls: AnyClass, _ sel: String) -> IMP? {
        guard let meta = object_getClass(cls),
              let method = class_getInstanceMethod(meta, NSSelectorFromString(sel)) else { return nil }
        return method_getImplementation(method)
    }

    private static func call1(_ cls: AnyClass, _ sel: String, _ arg: AnyObject) {
        guard let imp = classIMP(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyClass, Selector, AnyObject) -> Void
        unsafeBitCast(imp, to: Fn.self)(cls, NSSelectorFromString(sel), arg)
    }
}
