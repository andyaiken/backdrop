import Foundation
import Testing
@testable import BackdropCore

/// Inputs that once trapped: hand-edited show files, numbers typed into
/// fields, and packets from the network. Each must now be handled, not crash.
struct CrashHardeningTests {
    private func show(_ json: String) throws -> Show {
        try Show(jsonData: Data(json.utf8))
    }

    @Test func aCueNumberTooLargeForIntLeavesTheNextNumberEmpty() {
        var show = Show(cues: [Cue(number: "99999999999999999999", content: .blank(BlankContent()))])
        #expect(show.numberForInsertion(after: nil) == nil)
        #expect(show.numberForInsertion(after: 0) == nil)
        _ = show.insert(Cue(content: .blank(BlankContent())), after: 5)
        #expect(show.cues.count == 2)
    }

    @Test func fullWidthHexDigitsAreNotAColour() {
        #expect(RGB(hex: "#\u{FF21}\u{FF21}\u{FF21}\u{FF21}\u{FF21}\u{FF21}") == nil)
        #expect(CSSColour.parse("#\u{FF21}\u{FF21}\u{FF21}") == nil)
        #expect(RGB(hex: "#c8a24a") == RGB(0xC8, 0xA2, 0x4A))
    }

    @Test func aHugeContinueWaitIsCappedAtTheLongest() throws {
        let s = try show(#"{"version": 3, "cues": [{"kind": "blank", "continue": {"after": 1e300}}]}"#)
        #expect(s.cues.first?.continueMode == .after(ms: ContinueMode.longest))
    }

    @Test func pointsFarOffThePictureAreBroughtOntoIt() throws {
        let data = Data("[1e300, -1e300]".utf8)
        let p = try JSONDecoder().decode(PicturePoint.self, from: data)
        #expect(p == PicturePoint(x: 1, y: 0))
        #expect(PicturePoint(x: .nan, y: 0.2).clamped == PicturePoint(x: 0.5, y: 0.2))
        #expect(PictureRect(x: .nan, y: 0, width: 0.5, height: 0.5).clamped == PictureRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func cuesSharingAnIdAreGivenTheirOwn() throws {
        let id = UUID().uuidString
        let s = try show(#"{"version": 3, "cues": [{"id": "\#(id)", "kind": "blank"}, {"id": "\#(id)", "kind": "blank"}]}"#)
        #expect(s.cues.count == 2)
        #expect(s.cues[0].id != s.cues[1].id)
        #expect(s.cues[0].id.uuidString == id)
    }

    @Test func readoutsOfImpossibleNumbersDoNotTrap() {
        #expect(fixedDecimal(.nan, digits: 1) == "\u{2014}")
        #expect(fixedDecimal(.infinity, digits: 1) == "\u{2014}")
        #expect(fixedDecimal(1.25, digits: 9) == "1.250")
        #expect(roundHalfUp(.nan) == 0)
        #expect(roundHalfUp(1e300) > 0)
    }

    @Test func oscBundlesNestedTooDeepAreRefused() {
        // A message, wrapped in bundle after bundle.
        var packet = OSCMessage("/go").encoded()
        func bigEndian(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }
        func wrap(_ inner: [UInt8]) -> [UInt8] {
            Array("#bundle".utf8) + [0] + [UInt8](repeating: 0, count: 8) + bigEndian(inner.count) + inner
        }
        let shallow = wrap(wrap(packet))
        #expect(OSCMessage.parse(shallow) == [OSCMessage("/go")])
        for _ in 0..<5000 { packet = wrap(packet) }
        #expect(OSCMessage.parse(packet) == nil)
    }

    @Test func aTickClockLongRunningStillCounts() {
        let clock = TickClock(start: 0, tickMs: 18, holdTicks: 0, isInstant: true)
        #expect(clock.frame(at: .infinity) == 0)
        #expect(clock.frame(at: 1e300) > 0)
    }
}
