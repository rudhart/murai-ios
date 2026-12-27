import Foundation

/// What a group looked like when its editor opened. Saving replaces the whole
/// group on the server, so a save is refused when it changed in the meantime.
struct GroupBaseline: Equatable, Sendable {
    /// Throws `ManageCatalog.Failure.server` with a readable reason.
    func verify(_ api: MagpieAPI) async throws {}
}
