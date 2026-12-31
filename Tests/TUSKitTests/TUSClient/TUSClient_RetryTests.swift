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

    // MARK: - Cancelling
    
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
