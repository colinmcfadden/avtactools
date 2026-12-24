import CoreDocuments
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The one undo across the documents open (the LZ/PZ and the set of routes), when the app has one.
    @Entry public var undoAcross: UndoAcross?
}

/// Undo and redo from the keyboard and the system's gestures (⌘Z and ⇧⌘Z, a shake, and the three-finger swipe and pinch): a view
/// behind the map that is the first responder while no field is, and answers with an undo manager that is `UndoAcross`. A field being
/// typed in keeps them for itself (its own text's undo), as on the web.
public struct UndoKeys: UIViewRepresentable {
    let across: UndoAcross

    public init(_ across: UndoAcross) { self.across = across }

    public func makeUIView(context: Context) -> UndoResponderView {
        let view = UndoResponderView()
        view.manager.across = across
        return view
    }

    public func updateUIView(_ view: UndoResponderView, context: Context) { view.manager.across = across }
}

public final class UndoResponderView: UIView {
    let manager = AcrossUndoManager()
    private var observers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        // Once a field is done with, the keys come back here.
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.takeKeysSoon() }
                })
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override public var canBecomeFirstResponder: Bool { true }
    override public var undoManager: UndoManager? { manager }

    // Asked to let go (a tap on the map ends typing for whoever has the keys), it takes them again once nobody is typing.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        takeKeysSoon()
        return resigned
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        takeKeysSoon()
    }

    // After the field that had them has let go (and never while another has them).
    private func takeKeysSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, !self.isFirstResponder, !Self.someoneTyping(in: self.window) else { return }
            self.becomeFirstResponder()
        }
    }

    private static func someoneTyping(in window: UIWindow?) -> Bool {
        guard let window else { return false }
        func search(_ view: UIView) -> Bool {
            if view.isFirstResponder, view is UITextInput { return true }
            return view.subviews.contains(where: search)
        }
        return search(window)
    }

    override public var keyCommands: [UIKeyCommand]? {
        let undo = UIKeyCommand(
            title: "Undo", action: #selector(undoKey), input: "z", modifierFlags: .command,
            discoverabilityTitle: manager.canUndo ? "Undo \(manager.undoActionName)" : "Undo")
        let redo = UIKeyCommand(
            title: "Redo", action: #selector(redoKey), input: "z", modifierFlags: [.command, .shift],
            discoverabilityTitle: manager.canRedo ? "Redo \(manager.redoActionName)" : "Redo")
        undo.wantsPriorityOverSystemBehavior = true
        redo.wantsPriorityOverSystemBehavior = true
        return [undo, redo]
    }

    @objc private func undoKey() { if manager.canUndo { manager.undo() } }
    @objc private func redoKey() { if manager.canRedo { manager.redo() } }
}

/// An undo manager that is `UndoAcross`: what the system's shake and three-finger gestures, and its Undo and Redo, ask.
public final class AcrossUndoManager: UndoManager {
    weak var across: UndoAcross?

    override public var canUndo: Bool { MainActor.assumeIsolated { across?.canUndo ?? false } }
    override public var canRedo: Bool { MainActor.assumeIsolated { across?.canRedo ?? false } }
    override public var undoActionName: String { MainActor.assumeIsolated { across?.undoLabel ?? "" } }
    override public var redoActionName: String { MainActor.assumeIsolated { across?.redoLabel ?? "" } }
    override public func undo() { MainActor.assumeIsolated { _ = across?.undo() } }
    override public func redo() { MainActor.assumeIsolated { _ = across?.redo() } }
}

/// Undo and redo as the one across the documents: what each would do, in its words ("Undo move helicopter").
struct UndoRow: View {
    let undo: UndoAcross

    static func words(_ verb: String, _ label: String?) -> String {
        label.map { "\(verb) \($0.prefix(1).lowercased() + $0.dropFirst())" } ?? verb
    }

    var body: some View {
        HStack {
            Button {
                undo.undo()
            } label: {
                Label(Self.words("Undo", undo.undoLabel), systemImage: "arrow.uturn.backward")
            }
            .disabled(!undo.canUndo)
            Spacer()
            Button {
                undo.redo()
            } label: {
                Label(Self.words("Redo", undo.redoLabel), systemImage: "arrow.uturn.forward")
            }
            .disabled(!undo.canRedo)
        }
        .buttonStyle(.bordered)
        .font(.callout)
        .lineLimit(1)
    }
}
