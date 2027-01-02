import Contacts
import XCTest
@testable import ClaudeVision

@MainActor
final class HandsTests: XCTestCase {
    func testLinks() {
        XCTAssertEqual(Links.safe("https://maps.apple.com/?daddr=Main%20St")?.absoluteString, "https://maps.apple.com/?daddr=Main%20St")
        XCTAssertEqual(Links.safe("venmo://paycharge?amount=5")?.absoluteString, "venmo://", "only opened")
        for bad in ["tel:911", "sms:1", "shortcuts://run-shortcut?name=x", "javascript:alert(1)", "itms-services://?x", "http://a.b", "nothing", ""] { XCTAssertNil(Links.safe(bad), bad) }
        XCTAssertEqual(Links.call("(222) 222-2222", how: "phone")?.absoluteString, "tel:2222222222")
        XCTAssertEqual(Links.call("+1 717", how: "video")?.absoluteString, "facetime:+1717")
        XCTAssertEqual(Links.text("222 2222", "Hi & bye?")?.absoluteString, "sms:2222222&body=Hi%20%26%20bye%3F")
        XCTAssertEqual(Links.shortcut("My day", "a&b").absoluteString, "shortcuts://run-shortcut?name=My%20day&input=text&text=a%26b")
    }

    func testWaitsForTheScreenOnce() async throws {
        var isOn = false, taps: [String] = [], ran = 0
        let screen = OnScreen(isOn: { isOn }, remind: { taps.append($0) })
        try await screen.run("Tap to call Mom.") { ran += 1 }
        XCTAssertEqual(taps, ["Tap to call Mom."])
        try await screen.opened()
        XCTAssertEqual(ran, 0)
        XCTAssertThrowsError(try screen.needs("your photos", unless: false))
        isOn = true
        try await screen.opened()
        try await screen.opened()
        XCTAssertEqual(ran, 1)
    }

    func testReminderToTickOff() throws {
        let all = [Hands.Undone(id: "1", title: "Milk", list: "Groceries"), .init(id: "2", title: "Oat milk", list: "Groceries"), .init(id: "3", title: "Call the bank", list: "To do")]
        XCTAssertEqual(try Hands.pick("milk", from: all), "1")
        XCTAssertEqual(try Hands.pick("bank", from: all), "3")
        XCTAssertThrowsError(try Hands.pick("l", from: all))
        XCTAssertThrowsError(try Hands.pick("eggs", from: all))
        XCTAssertTrue(Hands.list(all).contains("Oat milk (Groceries)"))
    }

    func testSongsAndPeople() {
        XCTAssertEqual(MusicPlayer.ids(in: Data(#"{"results":[{"trackId":7},{"artistId":1},{"trackId":9}]}"#.utf8)), ["7", "9"])
        XCTAssertTrue(MusicPlayer.address("Nina Simone & me", "artist").absoluteString.contains("term=Nina%20Simone%20%26%20me"))
        let sam = CNMutableContact()
        sam.givenName = "Sam"; sam.familyName = "Lee"
        sam.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555 0100"))]
        sam.birthday = DateComponents(month: 3, day: 4)
        XCTAssertEqual(Hands.describe(sam), "Sam Lee; mobile 555 0100; birthday 3/4")
    }

    func testEverythingIsListed() {
        let can = Hands.shared.can
        for name in ["call", "draft", "music", "open", "reminder", "save_picture", "shortcut", "look:contact", "look:route", "look:screenshot"] { XCTAssertTrue(can.contains(name), name) }
    }

    func testALookThatHangsIsReported() async {
        let hands = Hands()
        hands.addLook("slow") { _, _ in try await Task.sleep(for: .seconds(5)); return .text("") }
        hands.addLook("bad") { _, _ in throw CloudError(message: "No.") }
        let found = await hands.find([["what": "slow"], ["what": "bad"], ["what": "unknown"]], patience: 0.2)
        XCTAssertEqual(found.map(\.text), ["Problem: it took too long.", "Problem: No."])
    }
}
