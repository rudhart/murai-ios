import Foundation

/// One switch, shared by every screen that names an account. It only changes
/// what is drawn; requests always use the server's own identifiers.
enum MRAccounts {
    static let hideKey = "remote.hideAccounts"

    /// A whole account label: "person@example.com" and "person" become "p•••n".
    static func label(_ value: String, hidden: Bool) -> String {
        guard hidden, !value.isEmpty else { return value }
        let name = value.split(separator: "@", maxSplits: 1).first.map(String.init) ?? value
        guard name.count > 2, let first = name.first, let last = name.last else { return "•••" }
        return "\(first)•••\(last)"
    }

    /// Prose or a composite caption: only the e-mail addresses inside it change.
    static func text(_ value: String, hidden: Bool) -> String {
        guard hidden else { return value }
        return value.replacing(#/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/#) { label(String($0.output), hidden: true) }
    }
}
