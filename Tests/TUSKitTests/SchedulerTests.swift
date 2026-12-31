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
}
