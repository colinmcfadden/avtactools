import SwiftUI

/// A field whose model settles what is typed (capitals, a longest length). Bound straight to such a model, a field is given back text it
/// did not type and drops the keys that land meanwhile; here it keeps what was typed until it is left, and follows the model only when the
/// value changed for some other reason (a person chosen from the list, the field cleared).
public struct SettlingTextField: View {
    private let title: String
    private let prompt: Text?
    private let axis: Axis
    private let read: () -> String
    private let write: (String) -> Void
    @State private var text = ""
    /// What the model made of the last thing typed.
    @State private var settled = ""
    @FocusState private var focused: Bool

    public init(
        _ title: String, prompt: Text? = nil, axis: Axis = .horizontal, read: @escaping () -> String, write: @escaping (String) -> Void
    ) {
        self.title = title
        self.prompt = prompt
        self.axis = axis
        self.read = read
        self.write = write
    }

    public var body: some View {
        TextField(title, text: $text, prompt: prompt, axis: axis)
            .focused($focused)
            .onChange(of: text) { _, typed in
                guard typed != settled else { return }
                write(typed)
                settled = read()
            }
            .onChange(of: read(), initial: true) { _, value in
                guard value != settled || text.isEmpty else { return }
                settled = value
                text = value
            }
            .onChange(of: focused) { _, now in if !now { text = settled } }
    }
}
