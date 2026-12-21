import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("NB16 · the switch that lets the helper pass signals on")
struct NB16_SuperDropPassOnSwitchTests {
    @Test func theDefaultIsOnOnlyWithBothOfNB15sSwitchesAndAChoiceWinsOverIt() {
        let none = SuperDropPassOnSettings()
        #expect(SuperDropPassOnSwitch.helpOn(stored: none, bothNB15SwitchesOn: true))
        #expect(!SuperDropPassOnSwitch.helpOn(stored: none, bothNB15SwitchesOn: false))
        #expect(!SuperDropPassOnSwitch.helpOn(stored: SuperDropPassOnSettings(help: false), bothNB15SwitchesOn: true))
        #expect(SuperDropPassOnSwitch.helpOn(stored: SuperDropPassOnSettings(help: true), bothNB15SwitchesOn: false))
    }

    @Test func theHelperPassesOnlyWhenEveryConditionHoldsAndStopsWhenOneGoes() {
        let on = SuperDropPassOnSettings(help: true)
        func passes(_ s: SuperDropPassOnSettings = on, bg: Bool = true, bt: Bool = true, asleep: Bool = false, mode: SuperDropVisibility = .everyone) -> Bool {
            SuperDropPassOnSwitch.helperPasses(stored: s, backgroundSwitch: bg, bluetoothSwitch: bt, asleep: asleep, mode: mode)
        }
        #expect(passes())
        #expect(passes(mode: .trusted))
        #expect(!passes(SuperDropPassOnSettings(help: false)))
        #expect(!passes(bg: false))
        #expect(!passes(bt: false))
        #expect(!passes(asleep: true))
        #expect(!passes(mode: .nobody))
    }

    @Test func theSettingsFileReadsLeniently() throws {
        let empty = try JSONDecoder().decode(SuperDropPassOnSettings.self, from: Data("{}".utf8))
        #expect(empty.help == nil)
        let off = try JSONDecoder().decode(SuperDropPassOnSettings.self, from: Data(#"{"help":false}"#.utf8))
        #expect(off.help == false)
    }
}
