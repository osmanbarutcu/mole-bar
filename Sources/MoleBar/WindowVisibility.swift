import AppKit
import SwiftUI

/// Görünümün penceresi ekranda görünür olunca `true`, kapanınca veya gizlenince `false` bildirir.
/// Neden `onDisappear` değil: `NSPopover` ve gizlenen pencerede SwiftUI `onDisappear` göndermeyebilir.
/// Pencere örtülürse de `false` gelir. Bu istenen davranıştır, çünkü görünmeyen kart ölçüm yapmamalı.
private final class VisibilityView: NSView {
    var onChange: (Bool) -> Void = { _ in }
    private var last: Bool?
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObserver()
        guard let window else { report(false); return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        report(window?.occlusionState.contains(.visible) ?? false)
    }

    /// Aynı değer art arda gelirse eylem bir kez çalışır.
    private func report(_ visible: Bool) {
        guard visible != last else { return }
        last = visible
        onChange(visible)
    }

    private func removeObserver() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

private struct VisibilityReader: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = VisibilityView()
        view.onChange = action
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? VisibilityView)?.onChange = action
    }
}

extension View {
    /// Pencere görünür olunca `action(true)`, görünmez olunca `action(false)` çalışır.
    func onWindowVisibility(_ action: @escaping (Bool) -> Void) -> some View {
        background(VisibilityReader(action: action))
    }
}
