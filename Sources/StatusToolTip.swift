import AppKit

/// Sets the status item's tooltip without leaving one stuck on screen.
///
/// AppKit can miss the mouse-exit event of a status item (for example when
/// the item is hidden or moved under the pointer). It then keeps the tooltip
/// up forever and, on every `toolTip` change, shows it again at the current
/// pointer position, in the middle of the screen. Clearing `toolTip` first
/// takes the stale window down.
enum StatusToolTip {
    static func update(_ view: NSView, text: String) {
        update(view, text: text, pointerInside: isPointerInside(view))
    }

    static func update(_ view: NSView, text: String, pointerInside: Bool) {
        if pointerInside {
            // A legitimately visible tooltip: do not make it blink.
            if view.toolTip != text { view.toolTip = text }
        } else {
            view.toolTip = nil
            view.toolTip = text
        }
    }

    private static func isPointerInside(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        return frame.contains(NSEvent.mouseLocation)
    }
}
