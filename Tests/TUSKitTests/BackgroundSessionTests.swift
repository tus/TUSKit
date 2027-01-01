import Foundation
@testable import TUSKit
import XCTest

final class BackgroundSessionTests: XCTestCase {
    func testReplacementReceivesCallbacksAfterPreviousAPIIsReleased() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        var api = TUSAPI(sessionConfiguration: configuration)
        weak var previous: TUSAPI?
        previous = api
        api = TUSAPI(sessionConfiguration: configuration)
        XCTAssertNil(previous)
        try checkCompletion(on: api)
    }

    func testRecreatingAPIWithSameIdentifierAfterRelease() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        var api: TUSAPI? = TUSAPI(sessionConfiguration: configuration)
        weak var previous: TUSAPI?
        previous = api
        api = nil
        XCTAssertNil(previous)
        try checkCompletion(on: TUSAPI(sessionConfiguration: configuration))
    }

    func testRecreatingAPIAfterTheSystemInvalidatedItsSession() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        let invalid = TUSAPI(sessionConfiguration: configuration)
        XCTAssertTrue(TUSAPI(sessionConfiguration: configuration).session === invalid.session)

        invalid.session.invalidateAndCancel()
        let isReplaced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            TUSAPI(sessionConfiguration: configuration).session !== invalid.session
        }, object: nil)
        wait(for: [isReplaced], timeout: 5)
        try checkCompletion(on: TUSAPI(sessionConfiguration: configuration))
    }

    func testOnlyOwnSessionsReceiveAllEvents() {
        XCTAssertFalse(TUSAPI(session: .shared).receivesAllEvents)
        XCTAssertTrue(TUSAPI(sessionConfiguration: .default).receivesAllEvents)
    }

    func testBothLiveAPIsReceiveTheirOwnCallbacks() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        let first = TUSAPI(sessionConfiguration: configuration)
        let second = TUSAPI(sessionConfiguration: configuration)
        try withExtendedLifetime((first, second)) {
            try checkCompletion(on: first)
            try checkCompletion(on: second)
        }
    }

    @available(iOS 15, macOS 12, watchOS 8, *)
    func testCustomBackgroundSessionIsRejectedEvenWithLaunchEventsDisabled() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        configuration.sessionSendsLaunchEvents = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "https://trails.example.net"))

        XCTAssertThrowsError(try TUSClient(server: url, session: session)) { error in
            guard case TUSClientError.customURLSessionWithBackgroundConfigurationNotSupported = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    @available(iOS 15, macOS 12, watchOS 8, *)
    func testTUSKitBackgroundSessionWorksWithLaunchEventsDisabled() throws {
        let configuration = URLSessionConfiguration.background(withIdentifier: "TUSKitTests.\(UUID())")
        configuration.sessionSendsLaunchEvents = false
        try checkCompletion(on: TUSAPI(sessionConfiguration: configuration))
    }

    func testBackgroundHandlerRunsOnceOnMainQueue() {
        let delegate = TUSSessionDelegate()
        let finished = expectation(description: "Background events delivered")
        var calls = 0
        delegate.registerBackgroundHandler {
            XCTAssertTrue(Thread.isMainThread)
            calls += 1
        }

        delegate.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        delegate.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        DispatchQueue.main.async {
            XCTAssertEqual(calls, 1)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }

    func testReattachmentDoesNotTakeOverAnActiveClientsTask() throws {
        let delegate = TUSSessionDelegate()
        let first = TUSAPI(session: .shared)
        let second = TUSAPI(session: .shared)
        first.progressDelegate = self
        let url = try XCTUnwrap(URL(string: "https://trails.example.net"))
        let task = URLSession.shared.dataTask(with: url)
        defer { task.cancel() }

        var completions = [String]()
        withExtendedLifetime(first) {
            XCTAssertTrue(delegate.register(task, owner: first) { _ in completions.append("first") })
            XCTAssertFalse(delegate.register(task, owner: second) { _ in completions.append("second") })
        }
        delegate.urlSession(.shared, task: task, didCompleteWithError: URLError(.cancelled))
        XCTAssertEqual(completions, ["first"])
    }

    func testReattachmentRoutesProgressAndCompletionToTheNewOwnerWhenTheClientIsGone() throws {
        let delegate = TUSSessionDelegate()
        let first = TUSAPI(session: .shared)
        let second = TUSAPI(session: .shared)
        let url = try XCTUnwrap(URL(string: "https://trails.example.net"))
        let task = URLSession.shared.dataTask(with: url)
        defer { task.cancel() }
        let id = UUID()
        task.taskDescription = id.uuidString

        first.progressDelegate = self
        XCTAssertTrue(delegate.register(task, owner: first) { _ in XCTFail("Replaced callback fired") })
        first.progressDelegate = nil
        second.progressDelegate = self
        var completed = false
        withExtendedLifetime((first, second)) {
            XCTAssertTrue(delegate.register(task, owner: second) { _ in completed = true })
            delegate.urlSession(.shared, task: task, didSendBodyData: 1, totalBytesSent: 1, totalBytesExpectedToSend: 2)
            delegate.urlSession(.shared, task: task, didCompleteWithError: URLError(.cancelled))
        }

        XCTAssertEqual(progressIDs, [id])
        XCTAssertTrue(completed)
    }

    func testLateCancellationDoesNotConsumeTheRetryCallback() throws {
        let delegate = TUSSessionDelegate()
        let api = TUSAPI(session: .shared)
        let url = try XCTUnwrap(URL(string: "https://trails.example.net"))
        let old = URLSession.shared.dataTask(with: url)
        let retry = URLSession.shared.dataTask(with: url)
        defer {
            old.cancel()
            retry.cancel()
        }
        let uploadID = UUID().uuidString
        old.taskDescription = uploadID
        retry.taskDescription = uploadID

        var completions = [String]()
        delegate.register(old, owner: api) { _ in completions.append("old") }
        delegate.register(retry, owner: api) { _ in completions.append("retry") }
        delegate.urlSession(.shared, task: old, didCompleteWithError: URLError(.cancelled))
        XCTAssertEqual(completions, ["old"])
        delegate.urlSession(.shared, task: retry, didCompleteWithError: URLError(.timedOut))
        XCTAssertEqual(completions, ["old", "retry"])
    }

    private var progressIDs = [UUID]()

    private func checkCompletion(on api: TUSAPI) throws {
        // Cancellation exercises the real session delegate without needing a TUS server.
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1/movie"))
        let finished = expectation(description: "The API that created the task receives its result")
        let metadata = UploadMetadata(id: UUID(), filePath: URL(fileURLWithPath: "/movie"), uploadURL: url, size: 1)
        let task = api.create(metaData: metadata, customHeaders: [:]) { _ in finished.fulfill() }
        task.cancel()
        withExtendedLifetime(api) {
            wait(for: [finished], timeout: 5)
        }
    }
}

extension BackgroundSessionTests: ProgressDelegate {
    func progressUpdated(forID id: UUID, totalBytesSent _: Int64, totalBytesExpectedToSend _: Int64) {
        progressIDs.append(id)
    }
}
