import SuperExplorerCore
import Testing

@Suite("X28 · A terminal that is not on screen is not painted all the time")
struct ScreenDrawingTests {
    @Test func whatIsShownIsDrawnPartByPart() {
        var screen = ScreenDrawing()
        let answers = (0..<100).map { screen.changed(isShown: true, now: Double($0) / 60) }
        #expect(answers.allSatisfy { $0 == .part })
        let due = screen.due(isShown: true, now: 2)
        #expect(due == nil && !screen.isOwed, "nothing is owed")
    }

    @Test func whatIsNotShownIsDrawnNowAndThen() {
        var screen = ScreenDrawing()
        // thirty changes a second for a minute; whoever is told to wait asks again when the wait is over
        var drawn: [Double] = [], ask: Double?
        func take(_ answer: ScreenDrawing.Answer?, _ now: Double) {
            switch answer {
            case nil: break
            case .part: Issue.record("the changes in between must be drawn, too")
            case .all: drawn.append(now)
            case .later(let seconds): if ask == nil { ask = now + seconds }
            }
        }
        for i in 0..<1800 {
            let now = 100 + Double(i) / 30
            if let at = ask, now >= at {
                ask = nil
                take(screen.due(isShown: false, now: now), now)
            }
            take(screen.changed(isShown: false, now: now), now)
        }
        #expect(drawn.count >= 28 && drawn.count <= 30, "\(drawn.count) drawings in a minute")
        #expect(zip(drawn, drawn.dropFirst()).allSatisfy { $1 - $0 >= ScreenDrawing.pause - 0.001 && $1 - $0 < ScreenDrawing.pause + 0.1 })
    }

    @Test func itIsDrawnAtOnceWhenItComesOnScreen() {
        var screen = ScreenDrawing()
        let first = screen.changed(isShown: false, now: 0)
        #expect(first == .all)
        let nothing = screen.due(isShown: true, now: 0.1)
        #expect(nothing == nil, "that one was drawn")
        let second = screen.changed(isShown: false, now: 0.5)
        #expect(second == .later(1.5))
        let asked = [(false, 0.6), (true, 0.7), (true, 0.8)].map { screen.due(isShown: $0.0, now: $0.1) }
        #expect(asked == [.later(1.4), .all, nil], "not before its time while it is hidden, then once")
        let third = screen.changed(isShown: true, now: 0.9)
        #expect(third == .part)
    }

    /// The last thing a program prints is drawn although nothing follows it and nobody says that the window shows.
    @Test func theLastChangeIsDrawnWhenItsWaitIsOver() {
        var screen = ScreenDrawing()
        _ = screen.changed(isShown: false, now: 10)
        guard case .later(let seconds) = screen.changed(isShown: false, now: 10.4) else {
            Issue.record("it has to wait")
            return
        }
        #expect(screen.isOwed)
        let due = screen.due(isShown: false, now: 10.4 + seconds)
        #expect(due == .all && !screen.isOwed)
    }

    /// The program prints on just as a wait ends, before the one who waits has asked: painted then, and changed again. He is told to wait on;
    /// with a plain "no" nobody would ask again, and the last line would be missing until the tab shows.
    @Test func whoAsksTooEarlyIsToldToWaitOn() {
        var screen = ScreenDrawing()
        let answers = [10.0, 10.5, 12.01, 12.02].map { screen.changed(isShown: false, now: $0) }
        guard case .all = answers[2], case .later = answers[3], case .later(let seconds) = screen.due(isShown: false, now: 12.03) else {
            Issue.record("\(answers)")
            return
        }
        #expect(screen.isOwed)
        let due = screen.due(isShown: false, now: 12.03 + seconds)
        #expect(due == .all && !screen.isOwed)
    }

    /// Output can come before anybody has said that the window shows.
    @Test func theFirstChangeThatIsShownDrawsWhatWasLeftOut() {
        var screen = ScreenDrawing()
        let answers = [(false, 0.0), (false, 1), (true, 1.1), (true, 1.2)].map { screen.changed(isShown: $0.0, now: $0.1) }
        #expect(answers == [.all, .later(1), .all, .part])
    }

    @Test func aClockThatGoesBackDoesNotStopTheDrawing() {
        var screen = ScreenDrawing()
        let answers = [1000.0, 5].map { screen.changed(isShown: false, now: $0) }
        #expect(answers == [.all, .all])
    }
}
