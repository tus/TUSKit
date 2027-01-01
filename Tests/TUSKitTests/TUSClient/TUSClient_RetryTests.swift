import XCTest
import TUSKit // ⚠️ No testable import. Make sure we test the public api here, and not against internals. Please look at TUSClientInternalTests if you want a testable import version.
final class TUSClient_RetryTests: XCTestCase {
    
    var client: TUSClient!
    var otherClient: TUSClient!
    var tusDelegate: TUSMockDelegate!
    var relativeStoragePath: URL!
    var fullStoragePath: URL!
    var data: Data!
    var mockTestID: String!
    
    private var receivedRequests: [URLRequest] {
        MockURLProtocol.receivedRequests(testID: mockTestID)
    }
    
    override func setUp() {
        super.setUp()
        
        relativeStoragePath = URL(string: UUID().uuidString)!
        mockTestID = UUID().uuidString
        
        MockURLProtocol.reset(testID: mockTestID)
        
        let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fullStoragePath = docDir.appendingPathComponent(relativeStoragePath.absoluteString)
        
        clearDirectory(dir: fullStoragePath)
        
        data = Data("abcdef".utf8)
        
        client = makeClient(storagePath: relativeStoragePath,
                            sessionIdentifier: "TEST-\(mockTestID!)",
                            mockTestID: mockTestID)
        tusDelegate = TUSMockDelegate()
        client.delegate = tusDelegate
        do {
            try client.reset()
        } catch {
            XCTFail("Could not reset \(error)")
        }
        
        prepareNetworkForSuccesfulUploads(data: data, testID: mockTestID)
    }
    
    override func tearDown() {
        super.tearDown()
        MockURLProtocol.reset(testID: mockTestID)
        clearDirectory(dir: fullStoragePath)
    }
    
    func testClientRetriesOnFailure() throws {
        prepareNetworkForErronousResponses(testID: mockTestID)
        
        let fileAmount = 2
        try upload(data: data, amount: fileAmount, shouldSucceed: false)
        
        let expectedRetryCount = 2
        XCTAssertEqual(fileAmount * (1 + expectedRetryCount), receivedRequests.count)
    }
    
    func testMakeSureMetadataWithTooManyErrorsArentLoadedOnStart() throws {
        prepareNetworkForErronousResponses(testID: mockTestID)
                                            
        // Pre-assertions
        XCTAssert(tusDelegate.failedUploads.isEmpty)
        
        let uploadCount = 5
        let uploadFailedExpectation = expectation(description: "Waiting for upload to fail")
        uploadFailedExpectation.expectedFulfillmentCount = uploadCount
        tusDelegate.uploadFailedExpectation = uploadFailedExpectation
        
        for _ in 0..<uploadCount {
            try client.upload(data: Data("hello".utf8))
        }
        
        waitForExpectations(timeout: 5, handler: nil)
        
        XCTAssert(tusDelegate.finishedUploads.isEmpty)
        XCTAssertEqual(uploadCount, tusDelegate.failedUploads.count)
        
        // Reload client, and see what happens
        client = makeClient(storagePath: relativeStoragePath,
                            sessionIdentifier: "TEST-\(mockTestID!)",
                            mockTestID: mockTestID)
        
        client.start()
        XCTAssert(tusDelegate.startedUploads.isEmpty)
    }

    // MARK: - Interrupted uploads

    func testRetryContinuesFromTheOffsetOfTheServer() throws {
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: 3, testID: mockTestID)
        
        try upload(data: data)
        
        XCTAssertEqual(["POST", "PATCH", "HEAD", "PATCH"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(["0", "3"], patchOffsets)
        XCTAssertEqual(1, tusDelegate.startedUploads.count, "A retry should not report a new start")
        XCTAssert(tusDelegate.failedUploads.isEmpty)
    }
    
    func testRetryOfAChunkContinuesFromTheOffsetOfTheServer() throws {
        makeChunkedClient(chunkSize: 2)
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: 3, testID: mockTestID)
        
        try upload(data: data)
        
        XCTAssertEqual(["0", "2", "3", "5"], patchOffsets)
        XCTAssert(tusDelegate.failedUploads.isEmpty)
    }
    
    func testRetryWithTheLargestChunkSize() throws {
        makeChunkedClient(chunkSize: .max)
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: 3, testID: mockTestID)
        
        try upload(data: data)
        
        XCTAssertEqual(["0", "3"], patchOffsets)
    }
    
    func testRetryLimitHoldsWhenOnlyTheStatusCallSucceeds() throws {
        prepareNetworkForSuccesfulStatusCall(data: data, testID: mockTestID)
        prepareNetworkForFailingUploads(testID: mockTestID)
        
        try upload(data: data, shouldSucceed: false)
        
        XCTAssertEqual(["POST", "PATCH", "HEAD", "PATCH", "HEAD", "PATCH"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.startedUploads.count)
        XCTAssertEqual(1, tusDelegate.failedUploads.count)
        XCTAssertEqual(0, client.remainingUploads)
    }
    
    func testRetryLimitHoldsWhenTheServerLosesDataItConfirmed() throws {
        makeChunkedClient(chunkSize: 2)
        prepareNetworkForSuccesfulStatusCall(data: data, testID: mockTestID) // Always reports offset 0
        MockURLProtocol.prepareResponse(for: "PATCH", testID: mockTestID) { headers in
            let isFirstChunk = headers?["Upload-Offset"] == "0"
            return MockURLProtocol.Response(status: isFirstChunk ? 204 : 500, headers: isFirstChunk ? ["Upload-Offset": "2"] : [:], data: nil)
        }
        
        try upload(data: data, shouldSucceed: false)
        
        XCTAssertEqual(["0", "2"], patchOffsets)
        XCTAssertEqual(1, tusDelegate.failedUploads.count)
    }
    
    func testRetrySendsCustomHeadersWithTheStatusCall() throws {
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: 3, testID: mockTestID)
        
        try upload(data: data, customHeaders: ["Authorization": "Bearer token"])
        
        XCTAssertEqual(4, receivedRequests.count)
        XCTAssert(receivedRequests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token" })
    }

    func testUploadIsReportedAsFinishedWhenOnlyTheLastResponseWasLost() throws {
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: data.count, testID: mockTestID)
        
        try upload(data: data)
        
        XCTAssertEqual(["POST", "PATCH", "HEAD"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.finishedUploads.count)
        XCTAssertEqual(0, client.remainingUploads)
        XCTAssert(try client.getStoredUploads().isEmpty)
    }
    
    func testUploadIsReportedOnceWhenTheStatusCallFinishesAfterTheLastRequest() throws {
        try resumeDuringLastRequest(requestDelay: 0.1, statusDelay: 0.4)
    }
    
    func testUploadIsReportedOnceWhenTheStatusCallFinishesBeforeTheLastRequest() throws {
        try resumeDuringLastRequest(requestDelay: 0.4, statusDelay: 0)
    }
    
    func testUploadThatFinishedBeforeARelaunchIsReportedOnce() throws {
        prepareFinishedStatusCall()
        let patchIsRunning = prepareSlowPatch()
        try client.upload(data: data)
        wait(for: [patchIsRunning], timeout: 5)
        client.stopAndCancelAll()
        waitForStrayRequests()
        XCTAssert(tusDelegate.finishedUploads.isEmpty)
        
        makeChunkedClient(chunkSize: 500 * 1024)
        client.start()
        client.start()
        waitForStrayRequests()
        
        XCTAssertEqual(["POST", "PATCH", "HEAD"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.finishedUploads.count)
        XCTAssertEqual(0, client.remainingUploads)
        XCTAssert(try client.getStoredUploads().isEmpty)
    }
    
    func testStartDoesNotScheduleAnUploadThatIsAlreadyScheduled() throws {
        prepareNetworkForInterruptedUpload(data: data, interruptedAt: 3, testID: mockTestID)
        // Call start() while the POST and HEAD requests are running, e.g. because the app comes back to the foreground.
        let client = self.client!
        MockURLProtocol.prepareResponse(for: "POST", testID: mockTestID) { _ in
            client.start()
            Thread.sleep(forTimeInterval: 0.3)
            return MockURLProtocol.Response(status: 201, headers: ["Location": "www.somefakelocation.com"], data: nil)
        }
        let size = String(data.count)
        MockURLProtocol.prepareResponse(for: "HEAD", testID: mockTestID) { _ in
            client.start()
            Thread.sleep(forTimeInterval: 0.3)
            return MockURLProtocol.Response(status: 200, headers: ["Upload-Length": size, "Upload-Offset": "3"], data: nil)
        }
        
        try upload(data: data)
        waitForStrayRequests()
        
        XCTAssertEqual(["POST", "PATCH", "HEAD", "PATCH"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.finishedUploads.count)
    }
    
    func testStartDoesNotScheduleAnUploadThatFinishesMeanwhile() throws {
        prepareFinishedStatusCall()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpAdditionalHeaders = [MockURLProtocol.testIDHeader: mockTestID!]
        let sessionQueue = OperationQueue()
        sessionQueue.maxConcurrentOperationCount = 1
        client = try TUSClient(server: URL(string: "https://tusd.tusdemo.net/files")!,
                               storageDirectory: relativeStoragePath,
                               session: URLSession(configuration: configuration, delegate: nil, delegateQueue: sessionQueue))
        client.delegate = tusDelegate
        let size = String(data.count)
        MockURLProtocol.prepareResponse(for: "PATCH", testID: mockTestID) { _ in
            sessionQueue.isSuspended = true // Holds the response, until start() has loaded the metadata.
            return MockURLProtocol.Response(status: 204, headers: ["Upload-Offset": size], data: nil)
        }
        
        try client.upload(data: data)
        waitForStrayRequests()
        sessionQueue.addOperation { Thread.sleep(forTimeInterval: 0.3) } // The upload finishes before start() goes on.
        XCTAssertEqual(1, client.start().count)
        sessionQueue.isSuspended = false
        waitForStrayRequests()
        
        XCTAssertEqual(["POST", "PATCH"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.finishedUploads.count)
        XCTAssertEqual(0, client.remainingUploads)
    }
    
    // MARK: - Cancelling
    
    func testCancelledUploadIsNotRetried() throws {
        prepareNetworkForSuccesfulStatusCall(data: data, testID: mockTestID)
        let patchIsRunning = prepareSlowPatch()
        
        let id = try client.upload(data: data)
        wait(for: [patchIsRunning], timeout: 5)
        try client.cancel(id: id)
        waitForStrayRequests()
        
        XCTAssertEqual(["POST", "PATCH"], receivedRequests.map(\.httpMethod))
        XCTAssert(tusDelegate.failedUploads.isEmpty)
    }
    
    func testDeletedUploadIsNotStoredAgainWhenItsRequestIsCancelled() throws {
        let filePath = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try data.write(to: filePath)
        defer { try? FileManager.default.removeItem(at: filePath) }
        let patchIsRunning = prepareSlowPatch()
        
        let id = try client.uploadFileAt(filePath: filePath)
        wait(for: [patchIsRunning], timeout: 5)
        XCTAssert(try client.cancelAndDelete(id: id))
        waitForStrayRequests()
        
        XCTAssert(try client.getStoredUploads().isEmpty)
        XCTAssert(tusDelegate.fileErrors.isEmpty)
    }

    // MARK: - Private helper methods for uploading
    
    /// The server has the whole file.
    private func prepareFinishedStatusCall(delay: TimeInterval = 0) {
        let size = String(data.count)
        MockURLProtocol.prepareResponse(for: "HEAD", testID: mockTestID) { _ in
            MockURLProtocol.Response(status: 200, headers: ["Upload-Length": size, "Upload-Offset": size], data: nil, delay: delay)
        }
    }
    
    private func resumeDuringLastRequest(requestDelay: TimeInterval, statusDelay: TimeInterval) throws {
        prepareFinishedStatusCall(delay: statusDelay)
        let patchIsRunning = expectation(description: "Waiting for PATCH request")
        let size = String(data.count)
        MockURLProtocol.prepareResponse(for: "PATCH", testID: mockTestID) { _ in
            patchIsRunning.fulfill()
            return MockURLProtocol.Response(status: 204, headers: ["Upload-Offset": size], data: nil, delay: requestDelay)
        }
        
        let id = try client.upload(data: data, preferredFileExtension: ".txt")
        wait(for: [patchIsRunning], timeout: 5)
        XCTAssert(try client.resume(id: id))
        waitForStrayRequests()
        
        XCTAssertEqual(["POST", "PATCH", "HEAD"], receivedRequests.map(\.httpMethod))
        XCTAssertEqual(1, tusDelegate.finishedUploads.count)
        XCTAssert(tusDelegate.failedUploads.isEmpty)
        XCTAssert(tusDelegate.fileErrors.isEmpty)
        XCTAssertEqual(0, client.remainingUploads)
    }
    
    /// Gives a test time to cancel a PATCH request while it is running.
    private func prepareSlowPatch() -> XCTestExpectation {
        let patchIsRunning = expectation(description: "Waiting for PATCH request")
        let size = String(data.count)
        MockURLProtocol.prepareResponse(for: "PATCH", testID: mockTestID) { _ in
            patchIsRunning.fulfill()
            Thread.sleep(forTimeInterval: 0.3)
            return MockURLProtocol.Response(status: 204, headers: ["Upload-Offset": size], data: nil)
        }
        return patchIsRunning
    }
    
    /// Gives requests that should not be there time to show up.
    private func waitForStrayRequests() {
        let waited = expectation(description: "Waiting for stray requests")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
    }

    private var patchOffsets: [String] {
        receivedRequests
            .filter { $0.httpMethod == "PATCH" }
            .compactMap { $0.value(forHTTPHeaderField: "Upload-Offset") }
    }
    
    private func makeChunkedClient(chunkSize: Int) {
        client = makeClient(storagePath: relativeStoragePath,
                            sessionIdentifier: "TEST-\(mockTestID!)",
                            chunkSize: chunkSize,
                            mockTestID: mockTestID)
        client.delegate = tusDelegate
    }

    private func waitForUploadsToFinish(_ amount: Int = 1) {
        let uploadExpectation = expectation(description: "Waiting for upload to finished")
        uploadExpectation.expectedFulfillmentCount = amount
        tusDelegate.finishUploadExpectation = uploadExpectation
        waitForExpectations(timeout: 6, handler: nil)
    }
    
    private func waitForUploadsToFail(_ amount: Int = 1) {
        let uploadFailedExpectation = expectation(description: "Waiting for upload to fail")
        uploadFailedExpectation.expectedFulfillmentCount = amount
        tusDelegate.uploadFailedExpectation = uploadFailedExpectation
        waitForExpectations(timeout: 6, handler: nil)
    }
    
    /// Upload data, a certain amount of times, and wait for it to be done.
    /// Can optionally prepare a failing upload too.
    @discardableResult
    private func upload(data: Data, amount: Int = 1, customHeaders: [String: String] = [:], shouldSucceed: Bool = true) throws -> [UUID] {
        let ids = try (0..<amount).map { _ -> UUID in
            return try client.upload(data: data, customHeaders: customHeaders)
        }
        
        if shouldSucceed {
            waitForUploadsToFinish(amount)
        } else {
            waitForUploadsToFail(amount)
        }

        return ids
    }
}
