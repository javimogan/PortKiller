import Foundation
import Testing
@testable import PortKiller

/// Real processes, spawned by the test itself: the only ones it is safe to kill.
@Suite(.serialized) struct KillTests {
    private func spawn(_ script: String) throws -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script]
        try task.run()
        return task
    }

    private func waitUntilGone(_ pid: Int32, timeout: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if Scanner.startTime(of: pid) == nil { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return Scanner.startTime(of: pid) == nil
    }

    @Test func sigtermStopsAPoliteProcess() async throws {
        let task = try spawn("exec sleep 60")
        let pid = task.processIdentifier
        #expect(Scanner.startTime(of: pid) != nil)
        #expect(Scanner.kill(pids: [pid]) == nil)
        task.waitUntilExit()
        #expect(task.terminationReason == .uncaughtSignal)
        #expect(task.terminationStatus == SIGTERM)
    }

    @Test func sigkillFollowsForAProcessThatIgnoresSigterm() async throws {
        let task = try spawn("trap '' TERM; while true; do sleep 0.1; done")
        let pid = task.processIdentifier
        try await Task.sleep(for: .milliseconds(200))
        #expect(Scanner.kill(pids: [pid]) == nil)
        try await Task.sleep(for: .milliseconds(800))
        #expect(task.isRunning, "SIGTERM is ignored, so it should still be alive before the 2.5s grace")
        task.waitUntilExit()
        #expect(task.terminationStatus == SIGKILL)
    }

    @Test func forceKillIsImmediate() async throws {
        let task = try spawn("trap '' TERM; while true; do sleep 0.1; done")
        try await Task.sleep(for: .milliseconds(200))
        #expect(Scanner.kill(pids: [task.processIdentifier], force: true) == nil)
        task.waitUntilExit()
        #expect(task.terminationStatus == SIGKILL)
    }

    @Test func wholeTreeGoesDown() async throws {
        // A parent with a child of its own, like `npm run dev` and its server.
        let task = try spawn("sleep 60 & echo $! ; wait")
        try await Task.sleep(for: .milliseconds(300))
        let parent = task.processIdentifier
        let rows = try Scanner.processes()
        let children = rows.filter { $0.ppid == parent }.map(\.pid)
        #expect(!children.isEmpty)
        Scanner.kill(pids: [parent] + children)
        task.waitUntilExit()
        for child in children {
            #expect(await waitUntilGone(child, timeout: 4))
        }
    }

    @Test func otherUsersProcessIsNotPermitted() {
        // launchd belongs to root: the kernel refuses, and the app must say so.
        #expect(Scanner.kill(pids: [1]) == .notPermitted)
    }
}
