#if os(macOS)
import Foundation
import Darwin
import os.log
import ACPModel

extension ACPProcessManager {
    /// Holds writer completions from settling pending `writeMessage` waiters
    /// until shutdown publishes its closed callback and fails them in order.
    nonisolated func beginWriteShutdownHold() {
        stateLock.withLock {
            if writeShutdownState == .open {
                writeShutdownState = .closing
            }
        }
    }

    /// Delivers a writer completion only while the connection is open, settling
    /// the waiter under `stateLock` so `.closing` cannot interleave before
    /// `wait.finish(error)` runs; once teardown enters `.closing`, pending
    /// waiters stay parked until `failPendingWrites(error:)` runs after the
    /// closed callback.
    nonisolated func completePendingWrite(wait: ACPWriteWait, error: Error?) {
        stateLock.withLock {
            guard writeShutdownState == .open else { return }
            pendingWrites.removeValue(forKey: ObjectIdentifier(wait))
            wait.finish(error)
        }
    }

    /// THE ONE END POLICY, every agent's: stdin closed behind the writes
    /// before it; the reader stopped, discarding what the agent was still
    /// saying; then, past `grace` for the agent's own end at its stdin's
    /// close — none by default — SIGTERM to its group, then SIGKILL to it
    /// two seconds on. A LEADER THAT ENDS ON ITS OWN STILL TAKES ITS GROUP:
    /// a program the agent started runs in the agent's group and outlives
    /// it, so the group takes a SIGTERM even where the agent ended within
    /// the grace. Returns once the process has exited, its exit recorded
    /// (`lastExit`), or once the kill is sent.
    func terminate(grace: TimeInterval = 0, deferWriteFailure: Bool = false) async {
        let writer = stateLock.withLock { () -> ACPStdinWriter? in
            if writeShutdownState == .open {
                writeShutdownState = .closing
            }
            let writer = stdinWriter
            stdinWriter = nil
            return writer
        }
        writer?.close()
        if !deferWriteFailure {
            failPendingWrites(error: ClientError.processNotRunning)
        }
        if attached {
            // The attached agent's end: its stdin closed, the reader
            // stopped without draining, nothing to signal.
            if let reader {
                await reader.stop()
                self.reader = nil
            }
            stderrLineContinuation?.finish()
            stderrLineContinuation = nil
            stderrLineStream = nil
            attached = false
            return
        }
        let proc = process
        let pgid = processGroupId
        let pid = proc?.pid

        // A terminate discards what the agent was still saying: the reader
        // stops without draining, and its sources close the read ends on
        // their own queue once they have cancelled — never here, since
        // closing a descriptor a source still monitors is undefined.
        if let reader {
            await reader.stop()
            self.reader = nil
        }
        stderrLineContinuation?.finish()
        stderrLineContinuation = nil
        stderrLineStream = nil

        if let proc {
            let exited = grace > 0 ? await proc.waitForExit(within: grace) : !proc.isRunning
            Self.signal(SIGTERM, group: pgid, pid: proc.pid)
            if !exited, !(await proc.waitForExit(within: 2.0)) {
                Self.signal(SIGKILL, group: pgid, pid: proc.pid)
                _ = await proc.waitForExit(within: 2.0)
            }
            // THE EXIT IS RECORDED BEFORE THE TERMINATE RETURNS: the reap
            // resumes these waits first and starts the task that handles the
            // exit after them, so that task can run after `Client.terminate`
            // has fired the closed sink, which `lastExit` is to precede. The
            // reader stopped above holds the tail still, and that task's own
            // write finds the same status and the same tail.
            if let status = proc.exitStatus {
                let tail = stderrTail
                stateLock.withLock {
                    if exitRecord == nil {
                        exitRecord = AgentExit(status: status, stderrTail: tail)
                    }
                }
            }
        }
        await ProcessRegistry.shared.removeProcess(pid: pid, pgid: pgid)
        process = nil
        processGroupId = nil

        stdoutPipe = nil
        stderrPipe = nil
    }

    /// A signal to the agent's group, or to the agent alone where it leads
    /// none.
    private static func signal(_ signal: Int32, group: pid_t?, pid: pid_t) {
        if let group {
            _ = killpg(group, signal)
        } else if pid > 0 {
            _ = kill(pid, signal)
        }
    }

    nonisolated func failPendingWrites(error: Error) {
        let waits = stateLock.withLock { () -> [ACPWriteWait] in
            writeShutdownState = .closed
            let waits = Array(pendingWrites.values)
            pendingWrites.removeAll()
            return waits
        }
        for wait in waits { wait.finish(error) }
    }

    func handleTermination(exitCode: Int32) async {
        beginWriteShutdownHold()
        let pid = process?.pid
        let pgid = processGroupId
        let wasAttached = attached
        // ORDERED AFTER THE LAST MESSAGE: the reader drains both pipes to
        // EOF on its own queue, delivering every frame still in them and
        // the framer's remainder, before this resumes — so the termination
        // callback below can never overtake output the agent wrote before
        // it exited.
        if let reader {
            await reader.finish()
            self.reader = nil
        }
        stderrLineContinuation?.finish()
        stderrLineContinuation = nil
        stderrLineStream = nil

        let writer = stateLock.withLock { () -> ACPStdinWriter? in
            if writeShutdownState == .open {
                writeShutdownState = .closing
            }
            let writer = stdinWriter
            stdinWriter = nil
            return writer
        }
        writer?.close()
        attached = false
        stdoutPipe = nil
        stderrPipe = nil
        process = nil
        processGroupId = nil

        logger.info("Agent process terminated with code: \(exitCode)")
        if !wasAttached {
            // A LEADER THAT ENDS ON ITS OWN STILL TAKES ITS GROUP: what it
            // started runs in its group and would outlive it.
            if let pgid { _ = killpg(pgid, SIGTERM) }
            let tail = stderrTail
            stateLock.withLock { exitRecord = AgentExit(status: exitCode, stderrTail: tail) }
            await ProcessRegistry.shared.removeProcess(pid: pid, pgid: pgid)
        }
        // The scoped form: a bare lock/unlock pair is not allowed across
        // an async context, and nothing here awaits inside it.
        let onTermination = handlerLock.withLock { self.onTermination }
        await onTermination?(exitCode)
        failPendingWrites(error: ClientError.processFailed(exitCode))
    }
}
#endif
