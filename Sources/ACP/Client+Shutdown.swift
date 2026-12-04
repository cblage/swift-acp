import Foundation
import os.log
import ACPModel

extension Client {
    public func terminate() async {
        await processManager.terminate(deferWriteFailure: true)

        notificationContinuation.finish()
        setDebugContinuation(nil)?.finish()
        debugStream = nil
        takeClosedSink()?()

        processManager.failPendingWrites(error: ClientError.processNotRunning)
        failAllRequests(error: ClientError.processNotRunning)
    }

    func handleTermination(exitCode: Int32) async {
        logger.info("Agent process terminated with code: \(exitCode)")

        notificationContinuation.finish()
        // After the last notification by construction: the process manager
        // drained the pipes on the reader's queue before calling here.
        takeClosedSink()?()

        processManager.failPendingWrites(error: ClientError.processFailed(exitCode))
        failAllRequests(error: ClientError.processFailed(exitCode))
    }

    /// Every pending request fails with `error`, every deadline is cancelled,
    /// and the early-response bookkeeping clears — teardown's one sweep.
    private func failAllRequests(error: Error) {
        for (_, continuation) in pendingRequests {
            continuation.resume(throwing: error)
        }
        pendingRequests.removeAll()
        for (_, deadline) in pendingTimeouts {
            deadline.cancel()
        }
        pendingTimeouts.removeAll()
        expectedRequestIds.removeAll()
        earlyResponses.removeAll()
    }
}
