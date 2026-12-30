import DesignSystem
import SwiftUI

/// The toast showing now, the first of those the store holds: three seconds, seven for one that offers something to do.
public struct ToastHost: View {
    let store: MapStore
    public init(_ store: MapStore) { self.store = store }

    public var body: some View {
        ZStack {
            if let toast = store.toasts.first {
                ToastView(toast) { store.done(toast) }
                    .id(toast.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.text).post()
                        try? await Task.sleep(for: .seconds(toast.action == nil ? 3 : 7))
                        if !Task.isCancelled { store.done(toast) }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.toasts.first)
    }
}
