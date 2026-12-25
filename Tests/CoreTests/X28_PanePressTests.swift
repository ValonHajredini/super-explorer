import SuperExplorerCore
import Testing

/// X28 — a press in a pane gives it the keyboard, whoever had it (`PanePress`).
@Suite("X28 · What a press in a pane does with the keyboard")
struct PanePressTests {
    @Test("the part that was pressed has the keyboard already: nothing moves (a name being edited stays edited)")
    func here() {
        for wasActive in [true, false] {
            for control in [true, false] {
                #expect(!PanePress.takesKeyboard(from: .here, paneWasActive: wasActive, onControl: control))
            }
        }
    }

    @Test("another pane, another shell, the preview or nobody has it: the pressed part takes it, also in the pane that is active already")
    func elsewhere() {
        for wasActive in [true, false] {
            for control in [true, false] {
                #expect(PanePress.takesKeyboard(from: .elsewhere, paneWasActive: wasActive, onControl: control))
            }
        }
    }

    @Test("a text is being typed in the search field: files, empty room and strips take the keyboard, a control of the same pane does not")
    func typing() {
        #expect(PanePress.takesKeyboard(from: .typingElsewhere, paneWasActive: true, onControl: false))
        #expect(!PanePress.takesKeyboard(from: .typingElsewhere, paneWasActive: true, onControl: true))
        // the press made another pane the active one: the active pane and the keyboard never part
        #expect(PanePress.takesKeyboard(from: .typingElsewhere, paneWasActive: false, onControl: true))
        #expect(PanePress.takesKeyboard(from: .typingElsewhere, paneWasActive: false, onControl: false))
    }
}

/// X10b / X28 — who gave another window the focus just after the app took Finder's place: the user or the system (`FocusGuardRules`).
@Suite("X28 · A click that the busy app got to late is still the user's")
struct FocusGuardRulesTests {
    @Test("a click a moment ago is the user's; one from before the Space switched is not")
    func made() {
        #expect(FocusGuardRules.isUsersDoing(madeAt: 10, handledAt: nil, now: 10.1))
        #expect(!FocusGuardRules.isUsersDoing(madeAt: 10, handledAt: nil, now: 10.6))
        #expect(!FocusGuardRules.isUsersDoing(madeAt: 10, handledAt: 10.05, now: 10.6))
    }

    @Test("the app was busy making the window: it got to the click 1.4 s later, and it counts")
    func late() {
        #expect(FocusGuardRules.isUsersDoing(madeAt: 10, handledAt: 11.4, now: 11.41))
        #expect(!FocusGuardRules.isUsersDoing(madeAt: 10, handledAt: 11.4, now: 12))
    }
}
