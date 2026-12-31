import AppKit
import XCTest
@testable import DispatchApp

/// Send Feedback: what goes to the board, and what the form says about the answer.
final class FeedbackTests: XCTestCase {
    func testAReportCarriesItsFactsAndTrimsTheText() throws {
        let r = Feedback.report(kind: .bug, text: "  The Reader jumps.\n ", appVersion: "1.4 (142)",
                                place: "Reader, in a window", screenshot: Data([1, 2, 3]), clientId: "abc")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        XCTAssertEqual(json["kind"] as? String, "bug")
        XCTAssertEqual(json["text"] as? String, "The Reader jumps.")
        XCTAssertEqual(json["appVersion"] as? String, "1.4 (142)")
        XCTAssertEqual(json["place"] as? String, "Reader, in a window")
        XCTAssertEqual(json["clientId"] as? String, "abc")
        XCTAssertEqual(json["macOS"] as? String, Feedback.macOSVersion)
        let shot = json["screenshot"] as! [String: String]
        XCTAssertEqual(shot["type"], "image/jpeg")
        XCTAssertEqual(shot["data"], "AQID")
    }

    func testNoScreenshotLeavesItOut() throws {
        let r = Feedback.report(kind: .idea, text: "Mute a thread", appVersion: "1", place: "Notifications",
                                screenshot: nil, clientId: "x")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        XCTAssertEqual(json["kind"] as? String, "idea")
        XCTAssertNil(json["screenshot"])
    }

    func testTheTokenIsNeverInTheBody() throws {
        let r = Feedback.report(kind: .bug, text: "x", appVersion: "1", place: "p", screenshot: nil, clientId: "c")
        let body = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(body.lowercased().contains("token"))
    }

    func testASentReportGivesItsNumber() {
        let data = Data(#"{"number":12,"link":"https://dispatch-feedback.space.fast/#/12"}"#.utf8)
        XCTAssertEqual(try Feedback.outcome(status: 201, data: data).get().number, 12)
        XCTAssertEqual(try Feedback.outcome(status: 200, data: data).get().number, 12, "a resend is the same report")
    }

    func testTheBoardsWordsShowOnARefusal() {
        let data = Data(#"{"error":"Write a line about it."}"#.utf8)
        guard case .failure(let f) = Feedback.outcome(status: 422, data: data) else { return XCTFail() }
        XCTAssertEqual(f.errorDescription, "Write a line about it.")
    }

    func testAnUnknownFailureSaysWhatHappened() {
        guard case .failure(let f) = Feedback.outcome(status: 502, data: Data("<html>".utf8)) else { return XCTFail() }
        XCTAssertTrue(f.errorDescription?.contains("502") == true)
        guard case .failure(let g) = Feedback.outcome(status: 401, data: Data()) else { return XCTFail() }
        XCTAssertEqual(g.errorDescription, "Sign in to Dispatch again, then send it.")
    }

    func testAScreenshotShrinksToFit() throws {
        let big = NSImage(size: NSSize(width: 3200, height: 1000))
        big.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 3200, height: 1000).fill(); big.unlockFocus()
        let data = try XCTUnwrap(Feedback.jpeg(big))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 1600)
        XCTAssertEqual(rep.pixelsHigh, 500)
    }
}
