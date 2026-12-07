import XCTest
@testable import HerdrNotch

// Made-up `hc events --json` output, shaped like herdr-core's first (snapshot) line.
private let snapshot = """
{"channel":null,"seq":263,"terminals":[\
{"address":"t1","state":"live","name":"docs","title":"Review notes | docs","cwd":"/Users/x/work/docs","parent":null,\
"status":{"app":"claude-code","state":"blocked","kind":"permission","msg":"trust this folder"},"status_ms":1700000000000,\
"labels":{"herdr.space":"sp1","herdr.tab":"tb1","where":"docs / 1","herdr.summary":"writes the docs"}},\
{"address":"m1/t5","state":"live","name":"build","title":"","cwd":"/home/u/api","parent":"m1/t4",\
"status":{"app":"codex","state":"working"},"status_ms":1600000000000,"labels":{"herdr.space":"spA","where":"api / 2"}},\
{"address":"t9","state":"live","name":"zsh","title":"zsh","cwd":"/Users/x","parent":null,"status":null,"labels":{}},\
{"address":"t3","state":"finished","name":"old","title":"","cwd":"/Users/x","parent":null,\
"status":{"app":"claude-code","state":"done"},"status_ms":1,"labels":{}}]}
{"terminal":"t1","status":{"app":"claude-code","state":"working"}}

"""

final class AppSourceTests: XCTestCase {
    func testSnapshotKeepsLiveAgentsOnly() throws {
        let agents = try XCTUnwrap(Store.parseSnapshot(Data(snapshot.utf8)))
        XCTAssertEqual(agents.map(\.id), ["t1", "m1/t5"])          // the plain shell and the finished terminal are left out
    }

    func testSnapshotFieldsOnThisMac() throws {
        let a = try XCTUnwrap(Store.parseSnapshot(Data(snapshot.utf8))?.first)
        XCTAssertEqual(a.machine, "")
        XCTAssertEqual(a.spaceID, "sp1")
        XCTAssertEqual(a.space, "docs")                               // from `where`, before " / "
        XCTAssertEqual(a.app, "claude-code")
        XCTAssertEqual(a.state, .blocked)
        XCTAssertEqual(a.title, "Review notes")                     // " | docs" is the space name again
        XCTAssertEqual(a.summary, "writes the docs")
        XCTAssertEqual(a.statusMs, 1700000000000)
        XCTAssertFalse(a.isChild)
    }

    func testSnapshotFieldsOnAnotherMachine() throws {
        let a = try XCTUnwrap(Store.parseSnapshot(Data(snapshot.utf8))?.last)
        XCTAssertEqual(a.machine, "m1")
        XCTAssertEqual(a.spaceID, "m1/spA")
        XCTAssertEqual(a.state, .working)
        XCTAssertEqual(a.title, "build")                            // empty title falls back to the name
        XCTAssertTrue(a.isChild)
        XCTAssertEqual(a.parent, "m1/t4")
    }

    func testOnlyTheFirstLineCounts() throws {
        // The second line says t1 went back to work; the snapshot line still says blocked.
        XCTAssertEqual(try XCTUnwrap(Store.parseSnapshot(Data(snapshot.utf8))?.first).state, .blocked)
    }

    func testNotASnapshot() {
        XCTAssertNil(Store.parseSnapshot(Data()))
        XCTAssertNil(Store.parseSnapshot(Data("not json\n".utf8)))
        XCTAssertNil(Store.parseSnapshot(Data("{\"error\":{\"code\":\"down\"}}\n".utf8)))
    }

    func testJumpSelectsTheSpaceThenFocusesThePane() throws {
        let a = try XCTUnwrap(Store.parseSnapshot(Data(snapshot.utf8))?.first)
        XCTAssertEqual(Store.jumpCommands(a), [["do", "space.select", "--id", "sp1"],
                                               ["do", "pane.focus", "--terminal", "t1"]])
    }
}
