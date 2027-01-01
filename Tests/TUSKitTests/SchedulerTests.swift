//
//  SchedulerTests.swift
//  
//
//  Created by Elvirion Antersijn on 17/03/2022.
//

import XCTest
@testable import TUSKit

private final class TestTask: ScheduledTask {
    var onRun: ((@escaping TaskCompletion) -> Void)?
    func run(completed: @escaping TaskCompletion) { onRun?(completed) }
    func cancel() {}
}

private final class TestDelegate: SchedulerDelegate {
    var makeNextTask: (() -> ScheduledTask?)?
    func didStartTask(task: ScheduledTask, scheduler: Scheduler) {}
    func didFinishTask(task: ScheduledTask, scheduler: Scheduler) {}
    func onError(error: Error, task: ScheduledTask, scheduler: Scheduler) -> ScheduledTask? { makeNextTask?() }
}

final class SchedulerTests: XCTestCase {
    
    private let scheduler = Scheduler()

    func testAddTask() {
        scheduler.addTask(task: TestTask())
        XCTAssertEqual(scheduler.allTasks.count, 1)
    }
    
    func testCancelTask() {
        let taskToCancel = TestTask()
        scheduler.addTask(task: taskToCancel)
        XCTAssertEqual(scheduler.allTasks.count, 1)
        
        scheduler.cancelTasks([taskToCancel])
        XCTAssertEqual(scheduler.allTasks.count, 0)
    }
    
    func testCancelledTaskDoesNotScheduleNewTasks() {
        let task = TestTask()
        let isRunning = expectation(description: "Waiting for task to run")
        var complete: TaskCompletion?
        task.onRun = { completed in
            complete = completed
            isRunning.fulfill()
        }
        scheduler.addTask(task: task)
        waitForExpectations(timeout: 5)
        
        scheduler.cancelTasks([task])
        complete?(.success([TestTask()]))
        
        XCTAssert(scheduler.allTasks.isEmpty)
    }
    
    func testFailedTaskIsReplacedWithoutAGap() {
        let delegate = TestDelegate()
        scheduler.delegate = delegate
        let nextTask = TestTask()
        let didLook = expectation(description: "Waiting for scheduled tasks")
        var tasksAfterFailure = [ScheduledTask]()
        delegate.makeNextTask = { [scheduler] in
            // Queues up a look at the tasks, for right after the failure is handled.
            DispatchQueue.global().async {
                tasksAfterFailure = scheduler.allTasks
                didLook.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.2)
            return nextTask
        }
        
        let task = TestTask()
        task.onRun = { $0(.failure(TUSClientError.emptyUploadRange)) }
        scheduler.addTask(task: task)
        waitForExpectations(timeout: 5)
        
        XCTAssert(tasksAfterFailure.first === nextTask)
    }
}
