import Foundation

/// Compare panes show one reply per model, so they read a message's rounds flattened.
extension ChatMessage {
    var thinking: String { rounds.map(\.thinking).filter { !$0.isEmpty }.joined(separator: "\n\n") }
    var tools: [ToolCall] { rounds.flatMap(\.tools) }
}
