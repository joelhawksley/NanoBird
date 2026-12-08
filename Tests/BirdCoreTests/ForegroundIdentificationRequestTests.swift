import XCTest
@testable import BirdCore

final class ForegroundIdentificationRequestTests: XCTestCase {
    func testColdLaunchWaitsForBothSceneAndViewInEitherOrder() {
        for viewFirst in [false, true] {
            var request = ForegroundIdentificationRequest()
            request.request(isBusy: false)
            XCTAssertFalse(request.consume(isActive: !viewFirst, isViewReady: viewFirst, isBusy: false))
            XCTAssertTrue(request.isPending)
            XCTAssertTrue(request.consume(isActive: true, isViewReady: true, isBusy: false))
            XCTAssertFalse(request.consume(isActive: true, isViewReady: true, isBusy: false))
        }
    }

    func testRepeatedRequestsCoalesceAndBusyInvocationsDoNotQueueAnotherRecording() {
        var request = ForegroundIdentificationRequest()
        request.request(isBusy: false)
        request.request(isBusy: false)
        XCTAssertTrue(request.consume(isActive: true, isViewReady: true, isBusy: false))
        request.request(isBusy: true)
        XCTAssertFalse(request.isPending)
        XCTAssertFalse(request.consume(isActive: true, isViewReady: true, isBusy: false))
    }

    func testManualStartWhileWaitingDropsPendingInvocation() {
        var request = ForegroundIdentificationRequest()
        request.request(isBusy: false)
        XCTAssertFalse(request.consume(isActive: false, isViewReady: true, isBusy: false))
        XCTAssertFalse(request.consume(isActive: true, isViewReady: true, isBusy: true))
        XCTAssertFalse(request.isPending)
        XCTAssertFalse(request.consume(isActive: true, isViewReady: true, isBusy: false))
    }

    func testCancelDiscardsPendingRequest() {
        var request = ForegroundIdentificationRequest()
        request.request(isBusy: false)
        request.cancel()
        XCTAssertFalse(request.consume(isActive: true, isViewReady: true, isBusy: false))
    }
}
