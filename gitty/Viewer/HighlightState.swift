import Observation

/// The identifier highlighted on every page, one at a time.
@MainActor @Observable
final class HighlightState {
    var current: IdentifierHighlight?
}
