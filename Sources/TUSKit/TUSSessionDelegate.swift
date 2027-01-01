import Foundation

/// A background session can outlive any individual TUSClient that creates tasks in it.
final class TUSSessionDelegate: NSObject, URLSessionDataDelegate {
    typealias Completion = (Result<(Data?, HTTPURLResponse), Error>) -> Void

    private struct Callback {
        weak var owner: TUSAPI?
        let completion: Completion
    }

    // Retries and chunks share an upload ID in taskDescription. Each request has its own taskIdentifier.
    private let queue = DispatchQueue(label: "com.tus.sessionDelegate")
    private var callbacks: [Int: Callback] = [:]
    private var taskData: [Int: Data] = [:]
    private var progressObservations: [Int: NSKeyValueObservation] = [:]
    private var backgroundHandler: (() -> Void)?

    @discardableResult
    func register(_ task: URLSessionTask, owner: TUSAPI, completion: @escaping Completion) -> Bool {
        let id = task.taskIdentifier
        return queue.sync {
            // A newly initialized client may find an in-flight upload that another
            // client is still managing. Only replace its callbacks if the original
            // client has been deallocated.
            guard callbacks[id]?.owner?.progressDelegate == nil else { return false }
            callbacks[id] = Callback(owner: owner, completion: completion)
            return true
        }
    }

    func observeProgress(of task: URLSessionTask, observation: NSKeyValueObservation) {
        let id = task.taskIdentifier
        queue.sync { progressObservations[id] = observation }
    }

    func registerBackgroundHandler(_ handler: @escaping () -> Void) {
        queue.sync { backgroundHandler = handler }
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        queue.sync { taskData[id, default: Data()].append(data) }
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        didSendBodyData _: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let id = task.taskIdentifier
        let owner = queue.sync { callbacks[id]?.owner }
        owner?.handleProgressForTask(task, totalBytesSent: totalBytesSent,
                                     totalBytesExpectedToSend: totalBytesExpectedToSend)
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let (callback, data) = queue.sync {
            progressObservations.removeValue(forKey: id)
            return (callbacks.removeValue(forKey: id), taskData.removeValue(forKey: id))
        }
        guard let callback else { return }

        if let error {
            callback.completion(.failure(TUSAPIError.underlyingError(error)))
        } else if let response = task.response as? HTTPURLResponse {
            callback.completion(.success((data, response)))
        } else {
            callback.completion(.failure(TUSAPIError.underlyingError(NetworkError.noHTTPURLResponse)))
        }
    }

    func urlSession(_: URLSession, didBecomeInvalidWithError _: Error?) {
        TUSAPI.forgetBackgroundSession(of: self)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        let handler = queue.sync {
            defer { backgroundHandler = nil }
            return backgroundHandler
        }
        if let handler {
            DispatchQueue.main.async { handler() }
        }
    }
}
