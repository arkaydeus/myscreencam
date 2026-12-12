import Testing

@testable import ProjectKit

struct CameraAspectChoiceTests {
    private let recorded = 16.0 / 9.0

    @Test func mapsModelValues() {
        #expect(CameraAspectChoice(sourceAspect: nil, customValue: nil) == .recorded)
        #expect(CameraAspectChoice(sourceAspect: 4.0 / 3.0, customValue: nil) == .ratio(4.0 / 3.0))
        #expect(CameraAspectChoice(sourceAspect: 16.0 / 9.0, customValue: nil) == .ratio(16.0 / 9.0))
        #expect(CameraAspectChoice(sourceAspect: 1.5, customValue: nil) == .custom)
    }

    @Test func choicesSetTheirValues() {
        #expect(CameraAspectChoice.recorded.sourceAspect(current: 1.5, recorded: recorded) == nil)
        #expect(CameraAspectChoice.ratio(4.0 / 3.0).sourceAspect(current: nil, recorded: recorded) == 4.0 / 3.0)
        #expect(CameraAspectChoice.custom.sourceAspect(current: 1.5, recorded: recorded) == 1.5)
        #expect(CameraAspectChoice.custom.sourceAspect(current: nil, recorded: recorded) == recorded)
    }

    /// Custom picked from Auto starts at the recorded ratio, which is also the named 16:9: it stays Custom (with
    /// its slider) while that value holds.
    @Test func customStaysCustomOnANamedValue() {
        let value = CameraAspectChoice.custom.sourceAspect(current: nil, recorded: recorded)
        #expect(CameraAspectChoice(sourceAspect: value, customValue: value) == .custom)
    }

    /// Undo puts the model back; the view's remembered custom value no longer matches, so the picker follows.
    @Test func undoFollowsTheModel() {
        let custom = recorded
        // Custom from Auto, then undo back to no correction.
        #expect(CameraAspectChoice(sourceAspect: nil, customValue: custom) == .recorded)
        // A slider edit from 4:3 to 1.5, then undo back to 4:3.
        #expect(CameraAspectChoice(sourceAspect: 4.0 / 3.0, customValue: 1.5) == .ratio(4.0 / 3.0))
        // Undo to an earlier unnamed ratio is still Custom.
        #expect(CameraAspectChoice(sourceAspect: 1.2, customValue: 1.5) == .custom)
        // Redo to the value Custom was slid to shows Custom again.
        #expect(CameraAspectChoice(sourceAspect: 1.5, customValue: 1.5) == .custom)
    }
}
