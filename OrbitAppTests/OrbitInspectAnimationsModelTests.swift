import XCTest
@testable import Orbit

@MainActor
final class OrbitInspectAnimationsModelTests: XCTestCase {

    private func send(_ ids: Range<Int>, gone: Bool, to model: OrbitAnimationsModel) {
        let added = ids.map { ["id": "a\($0)", "gone": gone] as [String: Any] }
        model.receive(type: "anim.batch", object: ["add": added], frame: OrbitInspectFrame(url: "", isMain: true))
    }

    func testPastTheLimitTheOldestFinishedAnimationsGoFirst() {
        let model = OrbitAnimationsModel()
        send(0..<10, gone: false, to: model)
        send(10..<50, gone: true, to: model)
        send(50..<520, gone: false, to: model)
        XCTAssertEqual(model.records.map(\.id), ((0..<10).map { $0 } + (30..<520)).map { "a\($0)" })
    }

    func testPastTheLimitWithNothingFinishedTheOldestGo() {
        let model = OrbitAnimationsModel()
        send(0..<510, gone: false, to: model)
        XCTAssertEqual(model.records.map(\.id), (10..<510).map { "a\($0)" })
    }
}
