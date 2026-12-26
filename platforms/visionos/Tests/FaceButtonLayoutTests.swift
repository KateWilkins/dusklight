import XCTest
@testable import DusklightVision

final class FaceButtonLayoutTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "FaceButtonLayoutTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testRawValuesMatchEngineModes() {
        XCTAssertEqual(FaceButtonLayout.automatic.rawValue, 0)
        XCTAssertEqual(FaceButtonLayout.nintendoLabels.rawValue, 1)
        XCTAssertEqual(FaceButtonLayout.positional.rawValue, 2)
        XCTAssertEqual(FaceButtonLayout.allCases.map(\.title), ["Automatic", "Nintendo Labels", "Positional"])
    }

    func testDefaultsToAutomaticAndAppliesItToGuestOnInit() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        XCTAssertEqual(model.faceButtonLayout, .automatic)
        XCTAssertEqual(guest.lastFaceButtonLayout, .automatic)
        XCTAssertEqual(guest.faceButtonLayoutApplyCount, 1)
    }

    func testChangingLayoutPersistsAndPropagatesToGuest() {
        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        model.faceButtonLayout = .positional
        XCTAssertEqual(guest.lastFaceButtonLayout, .positional)
        XCTAssertEqual(defaults.integer(forKey: PlayerModel.faceButtonLayoutDefaultsKey), FaceButtonLayout.positional.rawValue)

        model.faceButtonLayout = .nintendoLabels
        XCTAssertEqual(guest.lastFaceButtonLayout, .nintendoLabels)
        XCTAssertEqual(defaults.integer(forKey: PlayerModel.faceButtonLayoutDefaultsKey), FaceButtonLayout.nintendoLabels.rawValue)

        // Setting the same value again does not re-apply.
        let count = guest.faceButtonLayoutApplyCount
        model.faceButtonLayout = .nintendoLabels
        XCTAssertEqual(guest.faceButtonLayoutApplyCount, count)
    }

    func testStoredLayoutIsRestoredAndAppliedOnNextLaunch() {
        defaults.set(FaceButtonLayout.positional.rawValue, forKey: PlayerModel.faceButtonLayoutDefaultsKey)

        let guest = MockDusklightGuest()
        let model = PlayerModel(guest: guest, defaults: defaults)

        XCTAssertEqual(model.faceButtonLayout, .positional)
        XCTAssertEqual(guest.lastFaceButtonLayout, .positional)
    }

    func testUnknownStoredValueFallsBackToAutomatic() {
        defaults.set(99, forKey: PlayerModel.faceButtonLayoutDefaultsKey)

        let model = PlayerModel(guest: MockDusklightGuest(), defaults: defaults)
        XCTAssertEqual(model.faceButtonLayout, .automatic)
    }
}
