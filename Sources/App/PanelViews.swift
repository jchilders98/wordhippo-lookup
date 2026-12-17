import Cocoa

/// The floating panel: always on top, never takes focus from the app being edited.
final class FloatingPanel: NSPanel {
    var onCommandBracket: ((Int) -> Void)?   // mouse back / forward buttons: -1 / +1

    // The panel must NEVER become the key window: while it is key, keystrokes (including the ⌘V we send
    // to paste a replacement) are delivered to this app instead of Bear, and Bear's selection goes inactive.
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 { onCommandBracket?(-1); return }
        if event.buttonNumber == 4 { onCommandBracket?(1); return }
        super.otherMouseDown(with: event)
    }
}

/// A view that drags its window when dragged, and reports plain clicks / double clicks.
/// (Implemented by hand because the panel is non-activating and `isMovableByWindowBackground`
/// is unreliable over vibrancy + child controls.)
class DragView: NSView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private var startMouse = NSPoint.zero
    private var startOrigin = NSPoint.zero
    private var moved = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        moved = false
        if event.clickCount == 2 { onDoubleClick?() }
    }

    override func mouseDragged(with event: NSEvent) {
        let m = NSEvent.mouseLocation
        let dx = m.x - startMouse.x
        let dy = m.y - startMouse.y
        if abs(dx) > 3 || abs(dy) > 3 { moved = true }
        if moved { window?.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)) }
    }

    override func mouseUp(with event: NSEvent) {
        if !moved && event.clickCount == 1 { onClick?() }
    }
}

/// Bottom-right resize handle.
final class GripView: NSView {
    private var startMouse = NSPoint.zero
    private var startFrame = NSRect.zero
    var minSize = NSSize(width: 300, height: 300)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 1
        for i in 0..<3 {
            let o = CGFloat(i) * 4 + 4
            p.move(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + o))
            p.line(to: NSPoint(x: bounds.maxX - o, y: bounds.minY + 2))
        }
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startFrame = window?.frame ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let m = NSEvent.mouseLocation
        let newW = max(minSize.width, min(640, startFrame.width + (m.x - startMouse.x)))
        let newH = max(minSize.height, min(900, startFrame.height - (m.y - startMouse.y)))
        w.setFrame(NSRect(x: startFrame.minX, y: startFrame.maxY - newH, width: newW, height: newH), display: true)
    }
}

/// The collapsed "pill" showing just the word.
final class MiniPill: DragView {
    private let label = NSTextField(labelWithString: "")
    let closeButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 12, y: (frameRect.height - 16) / 2, width: frameRect.width - 40, height: 16)
        label.autoresizingMask = [.width]
        addSubview(label)

        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        if closeButton.image == nil { closeButton.title = "×" }
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.frame = NSRect(x: frameRect.width - 24, y: (frameRect.height - 16) / 2, width: 16, height: 16)
        closeButton.autoresizingMask = [.minXMargin]
        addSubview(closeButton)
        toolTip = "Click to expand"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setWord(_ word: String) { label.stringValue = word }

    var idealWidth: CGFloat {
        let w = (label.stringValue as NSString).size(withAttributes: [.font: label.font as Any]).width
        return min(max(w + 46, 96), 260)
    }
}

enum UI {
    static func iconButton(symbol: String, fallback: String, tint: NSColor, tip: String) -> NSButton {
        let b = NSButton()
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.imageScaling = .scaleProportionallyDown
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        if b.image == nil { b.title = fallback }
        b.contentTintColor = tint
        b.toolTip = tip
        return b
    }
}
