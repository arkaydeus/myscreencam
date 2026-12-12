/// The editor's choices for ``WebcamSettings/sourceAspect``: as recorded, a named ratio, or a custom ratio.
public enum CameraAspectChoice: Hashable, Sendable {
    /// No correction (`sourceAspect == nil`).
    case recorded
    /// One of ``named``.
    case ratio(Double)
    /// Any other ratio, set with a slider.
    case custom

    /// Camera-aspect corrections offered by name; anything else is ``custom``.
    public static let named: [(name: String, ratio: Double)] = [("16:9", 16.0 / 9.0), ("4:3", 4.0 / 3.0)]

    /// The choice to show for `sourceAspect`. `customValue` is the value Custom was last picked or slid at (view
    /// state, so undo never touches it): while the model still holds exactly that value Custom stays selected, even
    /// when it matches a named ratio. Once the model changes another way (undo, redo, a preset) the choice follows
    /// the model again, and no correction is always ``recorded``.
    public init(sourceAspect: Double?, customValue: Double?) {
        guard let sourceAspect else {
            self = .recorded
            return
        }
        if let customValue, abs(customValue - sourceAspect) < 1e-9 {
            self = .custom
        } else if let named = Self.named.first(where: { abs($0.ratio - sourceAspect) < 0.001 }) {
            self = .ratio(named.ratio)
        } else {
            self = .custom
        }
    }

    /// The `sourceAspect` picking this choice sets. Custom keeps the current correction, or starts from the
    /// recorded camera's ratio when there is none.
    public func sourceAspect(current: Double?, recorded: Double) -> Double? {
        switch self {
        case .recorded: nil
        case .ratio(let ratio): ratio
        case .custom: current ?? recorded
        }
    }
}
