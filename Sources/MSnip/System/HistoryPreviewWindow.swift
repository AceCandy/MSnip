import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 菜单栏「最近截图」按 `⌥ + 点击` 的居中预览窗口（关窗即由 `OnDemandWindowSlot` 彻底释放，不启动系统预览、零弹窗、零左上角偏移）
@MainActor
final class HistoryPreviewController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }

    private var window: OCRFloatingWindow?
    private var liveImageView: LiveTextImageView?
    private weak var historyRing: CaptureHistoryRing?
    private var entries: [CaptureHistoryEntry] = []
    private var currentIndex: Int = 0
    private var currentImage: CGImage?
    private var currentScale: CGFloat = 2.0
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func present(entries: [CaptureHistoryEntry], startIndex: Int, historyRing: CaptureHistoryRing) {
        guard !entries.isEmpty else { NSSound.beep(); return }
        self.entries = entries
        self.historyRing = historyRing
        self.currentIndex = min(max(0, startIndex), entries.count - 1)
        ensureWindowCreated()
        applyTheme()
        guard showEntry(at: currentIndex, center: true), let win = window else {
            window?.close()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
    }

    func ensureWindowCreated() {
        if window != nil { return }
        let win = OCRFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 320, height: 220)
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.hidesOnDeactivate = false
        // 高于贴图（.floating / +1），低于系统模态弹窗（.modalPanel）与菜单栏
        win.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.delegate = self
        win.closeOnSpace = true
        win.onEscape = { [weak win] in win?.close() }
        win.onStep = { [weak self] delta in self?.step(by: delta) }
        win.onCommandC = { [weak self] in self?.copyCurrent() }

        let view = LiveTextImageView(scaling: .scaleProportionallyUpOrDown)
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        view.autoresizingMask = [.width, .height]
        win.contentView = view
        self.liveImageView = view
        self.window = win
        applyTheme()

        if appearanceObserver == nil {
            appearanceObserver = NotificationCenter.default.addObserver(
                forName: .msnipAppearanceDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyTheme() }
            }
        }
    }

    private func applyTheme() {
        window?.appearance = GeekTheme.windowAppearance
        window?.backgroundColor = GeekTheme.windowBg
    }

    private func step(by delta: Int) {
        guard entries.count > 1 else { return }
        for offset in 1..<entries.count {
            let candidate = (currentIndex + delta * offset + entries.count * offset) % entries.count
            if showEntry(at: candidate, center: false) { return }
        }
        NSSound.beep()
    }

    @discardableResult
    private func showEntry(at idx: Int, center: Bool) -> Bool {
        guard entries.indices.contains(idx),
              let cg = historyRing?.loadCGImage(for: entries[idx]),
              let win = window, let view = liveImageView else {
            if center { NSSound.beep() }
            return false
        }
        let entry = entries[idx]
        currentIndex = idx
        currentImage = cg
        currentScale = max(1.0, entry.scaleFactor)
        let logical = NSSize(width: CGFloat(cg.width) / currentScale, height: CGFloat(cg.height) / currentScale)

        let targetScreen = (center || !win.isVisible) ? MSnipUITheme.activeScreen : (win.screen ?? MSnipUITheme.activeScreen)
        let vf = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fit = ImageTransform.fittedPinRect(baseSize: logical, visibleBounds: vf, preferredOrigin: nil, marginX: 80, marginY: 96)
        let contentSz = NSSize(width: max(320, fit.frame.width), height: max(220, fit.frame.height))
        let frameSz = win.frameRect(forContentRect: NSRect(origin: .zero, size: contentSz)).size
        if center || !win.isVisible {
            let origin = NSPoint(x: round(vf.midX - frameSz.width * 0.5), y: round(vf.midY - frameSz.height * 0.5))
            win.setFrame(NSRect(origin: origin, size: frameSz), display: true)
        } else {
            let old = win.frame
            let x = min(max(vf.minX + 12, round(old.midX - frameSz.width * 0.5)), vf.maxX - frameSz.width - 12)
            let y = min(max(vf.minY + 12, round(old.midY - frameSz.height * 0.5)), vf.maxY - frameSz.height - 12)
            win.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: frameSz), display: true)
        }

        win.title = "\(idx + 1) / \(entries.count) · \(entry.pixelWidth) × \(entry.pixelHeight)"
        view.configure(cgImage: cg, logicalSize: logical, highlightBlocks: false)
        return true
    }

    private func copyCurrent() {
        if liveImageView?.copySelectionIfActive() == true {
            ToastHUD.show(message: L("已复制划选文字"))
            return
        }
        guard let img = currentImage else { return }
        ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: currentScale)
        ToastHUD.show(message: L("已复制暂存截图 · %@ × %@", img.width, img.height))
    }

    func windowWillClose(_ notification: Notification) {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        liveImageView?.clearAll()
        liveImageView = nil
        currentImage = nil
        entries = []
        historyRing = nil
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        onWindowClosed?()
    }
}
