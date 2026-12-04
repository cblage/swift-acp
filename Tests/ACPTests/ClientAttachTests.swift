import XCTest
@testable import ACP
import ACPModel

/// The client over an agent the test plays on two pipes: a notification
/// written to the agent's stdout reaches the handler and the wire tap, a
/// request the client sends leaves on the agent's stdin and the tap, the
/// answer written back completes it, and EOF on stdout closes the client.
final class ClientAttachTests: XCTestCase {
    /// Event latch that records completion once and resumes async waiters
    /// without blocking a thread or reusing an `XCTestExpectation`.
    private final class CompletionSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func signal() {
            let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                guard !completed else { return [] }
                completed = true
                let pending = waiters
                waiters.removeAll()
                return pending
            }
            for waiter in pending { waiter.resume() }
        }

        func wait() async {
            await withCheckedContinuation { continuation in
                let done = lock.withLock { () -> Bool in
                    if completed { return true }
                    waiters.append(continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        }
    }

    private final class TrackedReadSource: @unchecked Sendable {
        let source: DispatchSourceRead
        let cancelled: CompletionSignal
        private var fired = false

        init(source: DispatchSourceRead, cancelled: CompletionSignal) {
            self.source = source
            self.cancelled = cancelled
        }

        func fire(_ readable: XCTestExpectation) {
            guard !fired else { return }
            fired = true
            source.cancel()
            readable.fulfill()
        }
    }

    private var trackedClients: [Client] = []
    private var trackedWriteHandles: [FileHandle] = []
    private var trackedReadHandles: [FileHandle] = []
    private var trackedReadSources: [TrackedReadSource] = []
    private var trackedReaderSignals: [CompletionSignal] = []
    private var trackedTasks: [Task<Void, Never>] = []

    override func tearDown() async throws {
        for handle in trackedWriteHandles { try? handle.close() }
        trackedWriteHandles.removeAll()
        for client in trackedClients { await client.terminate() }
        trackedClients.removeAll()
        for entry in trackedReadSources {
            entry.source.cancel()
            await entry.cancelled.wait()
        }
        trackedReadSources.removeAll()
        for signal in trackedReaderSignals {
            await signal.wait()
        }
        trackedReaderSignals.removeAll()
        for task in trackedTasks { await task.value }
        trackedTasks.removeAll()
        for handle in trackedReadHandles { try? handle.close() }
        trackedReadHandles.removeAll()
        try await super.tearDown()
    }

    private func track(client: Client, readHandle: FileHandle, writeHandle: FileHandle) {
        trackedClients.append(client)
        trackedReadHandles.append(readHandle)
        trackedWriteHandles.append(writeHandle)
    }

    private func closeWriteHandle(_ handle: FileHandle) throws {
        trackedWriteHandles.removeAll { $0 === handle }
        try handle.close()
    }

    private func closeReadHandle(_ handle: FileHandle) throws {
        trackedReadHandles.removeAll { $0 === handle }
        try handle.close()
    }

    /// Records shutdown callbacks, request failures, and actor/process-manager
    /// bookkeeping observed synchronously inside `onClosed`.
    private final class ShutdownTrace: @unchecked Sendable {
        private let lock = NSLock()
        private var timeline: [String] = []
        private var closes = 0
        private var closedCountWhenFailed: Int?
        private var pendingAtClose: [RequestId] = []
        private var expectedAtClose: [RequestId] = []
        private var timeoutsAtClose: [RequestId] = []
        private var earlyAtClose: [RequestId] = []
        private var pendingWritesAtClose = 0
        private var allTimeoutsActiveAtClose = false
        private var failedBeforeClose = false
        private var requestFailed = false
        private var notificationsAtClose = 0
        private var debugNilAtClose = false
        private var failure: Error?

        func recordNotification() {
            lock.withLock { timeline.append("notification") }
        }

        func recordClose(
            pending: [RequestId],
            expected: [RequestId],
            timeouts: [RequestId],
            earlyResponses: [RequestId],
            pendingWriteCount: Int,
            allTimeoutsActive: Bool,
            notificationsDelivered: Int,
            debugMessagesNil: Bool
        ) {
            lock.withLock {
                closes += 1
                timeline.append("closed")
                if closes == 1 {
                    pendingAtClose = pending
                    expectedAtClose = expected
                    timeoutsAtClose = timeouts
                    earlyAtClose = earlyResponses
                    pendingWritesAtClose = pendingWriteCount
                    allTimeoutsActiveAtClose = allTimeoutsActive
                    failedBeforeClose = requestFailed
                    notificationsAtClose = notificationsDelivered
                    debugNilAtClose = debugMessagesNil
                }
            }
        }

        func recordFailure(_ error: Error) {
            lock.withLock {
                requestFailed = true
                closedCountWhenFailed = closes
                failure = error
                timeline.append("failed")
            }
        }

        var events: [String] { lock.withLock { timeline } }
        var closedCount: Int { lock.withLock { closes } }
        var closedCountAtFailure: Int? { lock.withLock { closedCountWhenFailed } }
        var pendingIdsAtClose: [RequestId] { lock.withLock { pendingAtClose } }
        var expectedIdsAtClose: [RequestId] { lock.withLock { expectedAtClose } }
        var timeoutIdsAtClose: [RequestId] { lock.withLock { timeoutsAtClose } }
        var earlyIdsAtClose: [RequestId] { lock.withLock { earlyAtClose } }
        var pendingWriteCountAtClose: Int { lock.withLock { pendingWritesAtClose } }
        var hadActiveTimeoutsAtClose: Bool { lock.withLock { allTimeoutsActiveAtClose } }
        var didFailBeforeClose: Bool { lock.withLock { failedBeforeClose } }
        var notificationsDeliveredAtClose: Int { lock.withLock { notificationsAtClose } }
        var debugMessagesNilAtClose: Bool { lock.withLock { debugNilAtClose } }
        var recordedError: Error? { lock.withLock { failure } }
    }

    private func installShutdownObserver(
        on client: Client,
        trace: ShutdownTrace,
        closed: XCTestExpectation,
        notified: XCTestExpectation? = nil
    ) {
        client.setNotificationHandler(
            { notification in
                if notified != nil {
                    XCTAssertEqual(notification.method, "session/update")
                }
                trace.recordNotification()
                notified?.fulfill()
            },
            onClosed: { [weak client] in
                guard let client else { return }
                client.assumeIsolated { client in
                    trace.recordClose(
                        pending: Array(client.pendingRequests.keys),
                        expected: Array(client.expectedRequestIds),
                        timeouts: Array(client.pendingTimeouts.keys),
                        earlyResponses: Array(client.earlyResponses.keys),
                        pendingWriteCount: client.processManager.pendingWriteCount,
                        allTimeoutsActive: client.pendingTimeouts.values.allSatisfy {
                            !$0.isCancelled
                        },
                        notificationsDelivered: client.notificationsDelivered,
                        debugMessagesNil: client.debugMessages == nil
                    )
                }
                closed.fulfill()
            }
        )
    }

    /// Waits for the kernel readable event on `handle` using a tracked private
    /// `DispatchSourceRead` whose cancel handler always finishes before
    /// `handle` is retired.
    private func waitForReadablePipe(_ handle: FileHandle) async {
        let readable = expectation(description: "the request write entered stdin pipe")
        let cancelled = CompletionSignal()
        let queue = DispatchQueue(label: "org.acp.tests.pipe-readable")
        let source = DispatchSource.makeReadSource(
            fileDescriptor: handle.fileDescriptor, queue: queue)
        let entry = TrackedReadSource(source: source, cancelled: cancelled)
        trackedReadSources.append(entry)
        source.setEventHandler {
            entry.fire(readable)
        }
        source.setCancelHandler {
            cancelled.signal()
        }
        source.resume()
        await fulfillment(of: [readable], timeout: executionTimeAllowance)
        source.cancel()
        await cancelled.wait()
        trackedReadSources.removeAll { $0 === entry }
    }

    /// Drains one newline-terminated frame from `handle` on a tracked private
    /// thread whose completion is awaited after shutdown and before `handle`
    /// is closed on every path.
    private func startDrainingOneLine(
        from handle: FileHandle
    ) -> XCTestExpectation {
        let drained = expectation(description: "the private reader drained one frame")
        let done = CompletionSignal()
        trackedReaderSignals.append(done)
        Thread.detachNewThread {
            defer {
                done.signal()
                drained.fulfill()
            }
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty || chunk.contains(0x0A) {
                    break
                }
            }
        }
        return drained
    }

    /// The tap's record, under a lock: the taps land on two queues.
    private final class Taps: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [(DebugMessageDirection, Data)] = []
        func record(_ direction: DebugMessageDirection, _ data: Data) {
            lock.withLock { frames.append((direction, data)) }
        }
        var directions: [DebugMessageDirection] { lock.withLock { frames.map(\.0) } }
        var methods: [String?] {
            lock.withLock {
                frames.map { _, data in
                    (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["method"] as? String
                }
            }
        }
    }

    func testAnAttachedClientReadsWritesTapsAndClosesAtEOF() async throws {
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        let taps = Taps()
        client.setWireTap { direction, data in taps.record(direction, data) }
        let notified = expectation(description: "the notification reached the handler")
        let closed = expectation(description: "the client closed at EOF")
        client.setNotificationHandler(
            { notification in
                XCTAssertEqual(notification.method, "session/update")
                notified.fulfill()
            },
            onClosed: { closed.fulfill() }
        )
        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let update =
            #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hi"}}}}"#
        agentOut.fileHandleForWriting.write(Data((update + "\n").utf8))
        await fulfillment(of: [notified], timeout: 5)

        // The agent's side of the request: its line read off stdin on a
        // thread of its own, then answered under the client's id.
        let requestLine = Task.detached { agentIn.fileHandleForReading.availableData }
        async let response = client.initialize(
            capabilities: ClientCapabilities(
                fs: FileSystemCapabilities(readTextFile: false, writeTextFile: false),
                terminal: false),
            timeout: 5)
        let request = await requestLine.value
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(object["method"] as? String, "initialize")
        let id = try XCTUnwrap(object["id"])
        let reply = #"{"jsonrpc":"2.0","id":\#(id),"result":{"protocolVersion":1,"agentCapabilities":{}}}"#
        agentOut.fileHandleForWriting.write(Data((reply + "\n").utf8))
        let initialized = try await response
        XCTAssertEqual(initialized.protocolVersion, 1)

        XCTAssertEqual(taps.directions, [.incoming, .outgoing, .incoming])
        XCTAssertEqual(taps.methods, ["session/update", "initialize", nil])

        try agentOut.fileHandleForWriting.close()
        await fulfillment(of: [closed], timeout: 5)
        await client.terminate()
    }

    /// A delegate set on a connection already reading answers the request
    /// the agent sends the moment `setDelegate` returns.
    func testADelegateSetOnALiveConnectionAnswersTheNextRequest() async throws {
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)
        let delegate = MockClientDelegate()
        await client.setDelegate(delegate)

        let responseLine = Task.detached { agentIn.fileHandleForReading.availableData }
        let request =
            #"{"jsonrpc":"2.0","id":3,"method":"fs/read_text_file","params":{"sessionId":"s","path":"/notes.txt"}}"#
        agentOut.fileHandleForWriting.write(Data((request + "\n").utf8))
        let response = await responseLine.value
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 3)
        XCTAssertNil(object["error"])
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["content"] as? String, "mock content")

        try agentOut.fileHandleForWriting.close()
        await client.terminate()
        withExtendedLifetime(delegate) {}
    }

    /// A request whose write is still in flight when the client terminates
    /// fails with `processNotRunning` once the write lands: the terminate's
    /// sweep ran while the write held it, and a request registered after
    /// that sweep would wait for an answer and a sweep that never come.
    func testARequestWhoseWriteOutlivesTheTerminateFailsWhenTheWriteLands() async throws {
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        // A megabyte, past any pipe's buffer, with nobody reading stdin: the
        // write holds the request until the drain below.
        let text = String(repeating: "x", count: 1 << 20)
        let ended = expectation(description: "the request ended")
        Task {
            defer { ended.fulfill() }
            do {
                _ = try await client.sendPrompt(
                    sessionId: SessionId("s"), content: [.text(TextContent(text: text))])
                XCTFail("The request returned an answer the agent never sent")
            } catch ClientError.processNotRunning {
                // The error the terminate's sweep gives a pending request.
            } catch {
                XCTFail("Expected processNotRunning, got \(error)")
            }
        }

        // The write in flight: its first bytes are in the pipe, so it runs on
        // the stdin queue ahead of the close the terminate queues behind it.
        let readEnd = agentIn.fileHandleForReading.fileDescriptor
        let writing = await Task.detached { () -> Bool in
            var reader = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
            return poll(&reader, 1, 5_000) == 1
        }.value
        XCTAssertTrue(writing, "The request's write never began")
        await client.terminate()

        // The drain, after the terminate's sweep: the write lands, and the
        // close queued behind it ends the read.
        let drained = expectation(description: "stdin read to its close")
        DispatchQueue.global().async {
            _ = try? agentIn.fileHandleForReading.readToEnd()
            drained.fulfill()
        }
        await fulfillment(of: [drained], timeout: 5)
        await fulfillment(of: [ended], timeout: 5)
        try agentOut.fileHandleForWriting.close()
    }

    /// Explicit termination publishes `onClosed` once on the actor after
    /// finishing the notification and debug streams and before failing any
    /// admitted pending request with `processNotRunning`.
    func testTerminateNotifiesClosedBeforeFailingPendingRequestsOnce() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let closed = expectation(description: "the closed callback fired on terminate")
        installShutdownObserver(on: client, trace: trace, closed: closed)

        await client.enableDebugStream()
        let maybeDebugStream = await client.debugMessages
        let debugStream = try XCTUnwrap(maybeDebugStream)
        let debugEnded = expectation(description: "the debug stream finished on terminate")
        let debugTask = Task {
            for await _ in debugStream {}
            debugEnded.fulfill()
        }
        trackedTasks.append(debugTask)

        let notifications = await client.notifications
        let notificationsEnded = expectation(
            description: "the notification stream finished on terminate")
        let notificationsTask = Task {
            for await _ in notifications {}
            notificationsEnded.fulfill()
        }
        trackedTasks.append(notificationsTask)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let requestId = RequestId.number(1)
        let earlyId = RequestId.number(2)
        let registered = expectation(description: "the pending request registered on the actor")
        let failed = expectation(description: "the pending request failed on terminate")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.awaitAdmittedRequest(
                    id: requestId,
                    timeout: allowance,
                    earlyResponseId: earlyId
                ) {
                    registered.fulfill()
                }
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)
        await fulfillment(of: [registered], timeout: allowance)

        await client.terminate()
        await fulfillment(of: [closed, failed, debugEnded, notificationsEnded], timeout: allowance)

        // Closing stdout and terminating again must not invoke `onClosed` twice.
        try closeWriteHandle(agentOut.fileHandleForWriting)
        await client.terminate()

        XCTAssertEqual(trace.events, ["closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.pendingIdsAtClose, [requestId])
        XCTAssertEqual(trace.expectedIdsAtClose, [requestId])
        XCTAssertEqual(trace.timeoutIdsAtClose, [requestId])
        XCTAssertEqual(trace.earlyIdsAtClose, [earlyId])
        XCTAssertTrue(trace.hadActiveTimeoutsAtClose)
        XCTAssertTrue(trace.debugMessagesNilAtClose)
        guard case ClientError.processNotRunning? = trace.recordedError else {
            return XCTFail(
                "Expected processNotRunning, got \(String(describing: trace.recordedError))")
        }
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
        let debugAfterTerminate = await client.debugMessages
        XCTAssertNil(debugAfterTerminate)
    }

    /// Attached-pipe EOF drains any trailing notification first, publishes
    /// `onClosed` once on the actor before failing admitted pending requests
    /// with `processFailed(0)`, and clears shutdown bookkeeping afterward.
    func testEOFNotifiesClosedBeforeFailingPendingRequestsOnce() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let notified = expectation(description: "the final notification reached the handler")
        let closed = expectation(description: "the closed callback fired at EOF")
        installShutdownObserver(on: client, trace: trace, closed: closed, notified: notified)

        let notifications = await client.notifications
        let notificationsEnded = expectation(
            description: "the notification stream finished at EOF")
        let notificationsTask = Task {
            for await _ in notifications {}
            notificationsEnded.fulfill()
        }
        trackedTasks.append(notificationsTask)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let requestId = RequestId.number(1)
        let earlyId = RequestId.number(2)
        let registered = expectation(description: "the pending request registered on the actor")
        let failed = expectation(description: "the pending request failed at EOF")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.awaitAdmittedRequest(
                    id: requestId,
                    timeout: allowance,
                    earlyResponseId: earlyId
                ) {
                    registered.fulfill()
                }
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)
        await fulfillment(of: [registered], timeout: allowance)

        // Write a trailing notification immediately before closing stdout so EOF
        // drains it first, fires `onClosed`, and only then fails pending requests.
        let update =
            #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","#
            + #""update":{"sessionUpdate":"agent_message_chunk","#
            + #""content":{"type":"text","text":"last"}}}}"#
        try agentOut.fileHandleForWriting.write(contentsOf: Data((update + "\n").utf8))
        try closeWriteHandle(agentOut.fileHandleForWriting)

        await fulfillment(of: [notified, closed, failed, notificationsEnded], timeout: allowance)

        // A subsequent terminate must not invoke `onClosed` a second time.
        await client.terminate()

        XCTAssertEqual(trace.events, ["notification", "closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.notificationsDeliveredAtClose, 1)
        XCTAssertEqual(trace.pendingIdsAtClose, [requestId])
        XCTAssertEqual(trace.expectedIdsAtClose, [requestId])
        XCTAssertEqual(trace.timeoutIdsAtClose, [requestId])
        XCTAssertEqual(trace.earlyIdsAtClose, [earlyId])
        XCTAssertTrue(trace.hadActiveTimeoutsAtClose)
        guard case ClientError.processFailed(0)? = trace.recordedError else {
            return XCTFail(
                "Expected processFailed(0), got \(String(describing: trace.recordedError))")
        }
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
    }

    /// Explicit termination publishes `onClosed` once before releasing a
    /// request still blocked in `writeMessage` with `processNotRunning`.
    func testTerminateNotifiesClosedBeforeFailingPendingWriteOnce() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let closed = expectation(description: "the closed callback fired on terminate")
        installShutdownObserver(on: client, trace: trace, closed: closed)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let payload = String(repeating: "x", count: 1 << 20)
        let failed = expectation(description: "the blocked write failed on terminate")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.sendRequest(
                    method: "test/blocked-terminate", params: payload, timeout: allowance)
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)

        await waitForReadablePipe(agentIn.fileHandleForReading)

        await client.terminate()
        await fulfillment(of: [closed, failed], timeout: allowance)

        try closeWriteHandle(agentOut.fileHandleForWriting)
        await client.terminate()

        XCTAssertEqual(trace.events, ["closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.pendingWriteCountAtClose, 1)
        XCTAssertEqual(trace.expectedIdsAtClose, [.number(1)])
        guard case ClientError.processNotRunning? = trace.recordedError else {
            return XCTFail(
                "Expected processNotRunning, got \(String(describing: trace.recordedError))")
        }
        let manager = await client.processManager
        XCTAssertEqual(manager.pendingWriteCount, 0)
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
    }

    /// Attached-pipe EOF drains any trailing notification and publishes
    /// `onClosed` once before releasing a request still blocked in
    /// `writeMessage` with `processFailed(0)`.
    func testEOFNotifiesClosedBeforeFailingPendingWriteOnce() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let notified = expectation(description: "the final notification reached the handler")
        let closed = expectation(description: "the closed callback fired at EOF")
        installShutdownObserver(on: client, trace: trace, closed: closed, notified: notified)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let payload = String(repeating: "x", count: 1 << 20)
        let failed = expectation(description: "the blocked write failed at EOF")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.sendRequest(
                    method: "test/blocked-eof", params: payload, timeout: allowance)
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)

        await waitForReadablePipe(agentIn.fileHandleForReading)

        let update =
            #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","#
            + #""update":{"sessionUpdate":"agent_message_chunk","#
            + #""content":{"type":"text","text":"last"}}}}"#
        try agentOut.fileHandleForWriting.write(contentsOf: Data((update + "\n").utf8))
        try closeWriteHandle(agentOut.fileHandleForWriting)

        await fulfillment(of: [notified, closed, failed], timeout: allowance)
        await client.terminate()

        XCTAssertEqual(trace.events, ["notification", "closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.notificationsDeliveredAtClose, 1)
        XCTAssertEqual(trace.pendingWriteCountAtClose, 1)
        XCTAssertEqual(trace.expectedIdsAtClose, [.number(1)])
        guard case ClientError.processFailed(0)? = trace.recordedError else {
            return XCTFail(
                "Expected processFailed(0), got \(String(describing: trace.recordedError))")
        }
        let manager = await client.processManager
        XCTAssertEqual(manager.pendingWriteCount, 0)
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
    }

    /// An ordinary write completion arriving while teardown holds writes does
    /// not resume the request ahead of `onClosed`; EOF still publishes
    /// `onClosed` first and then fails the held write with `processFailed(0)`.
    func testOrdinaryWriteCompletionDuringTeardownWaitsForClosedBeforeFailing() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let closed = expectation(description: "the closed callback fired at EOF")
        installShutdownObserver(on: client, trace: trace, closed: closed)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let payload = String(repeating: "x", count: 1 << 20)
        let failed = expectation(description: "the held write failed at EOF")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.sendRequest(
                    method: "test/complete-in-teardown", params: payload, timeout: allowance)
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)

        await waitForReadablePipe(agentIn.fileHandleForReading)

        // Enter the teardown hold, then drain stdin so the blocked write's
        // ordinary completion callback runs on ACPStdinWriter's serial queue
        // ahead of the 0-byte probe while teardown is still before `onClosed`.
        let manager = await client.processManager
        manager.beginWriteShutdownHold()
        let writerCallbackRan = expectation(description: "the blocked write completion ran")
        manager.write(Data()) { _ in writerCallbackRan.fulfill() }
        let drained = startDrainingOneLine(from: agentIn.fileHandleForReading)
        await fulfillment(of: [drained, writerCallbackRan], timeout: allowance)

        XCTAssertEqual(manager.pendingWriteCount, 1)

        try closeWriteHandle(agentOut.fileHandleForWriting)
        await fulfillment(of: [closed, failed], timeout: allowance)
        await client.terminate()

        XCTAssertEqual(trace.events, ["closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.pendingWriteCountAtClose, 1)
        XCTAssertEqual(trace.pendingIdsAtClose, [])
        XCTAssertEqual(trace.expectedIdsAtClose, [.number(1)])
        guard case ClientError.processFailed(0)? = trace.recordedError else {
            return XCTFail(
                "Expected processFailed(0), got \(String(describing: trace.recordedError))")
        }
        XCTAssertEqual(manager.pendingWriteCount, 0)
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
    }

    /// A broken-pipe write error arriving while teardown holds writes does not
    /// resume the request ahead of `onClosed`; `terminate()` publishes
    /// `onClosed` first and then fails the held write with `processNotRunning`.
    func testWriteErrorDuringTeardownWaitsForClosedBeforeFailing() async throws {
        let allowance = executionTimeAllowance
        let agentOut = Pipe()
        let agentIn = Pipe()
        let client = Client()
        track(
            client: client,
            readHandle: agentIn.fileHandleForReading,
            writeHandle: agentOut.fileHandleForWriting
        )

        let trace = ShutdownTrace()
        let closed = expectation(description: "the closed callback fired on terminate")
        installShutdownObserver(on: client, trace: trace, closed: closed)

        try await client.attach(
            reading: agentOut.fileHandleForReading, writing: agentIn.fileHandleForWriting)

        let payload = String(repeating: "x", count: 1 << 20)
        let failed = expectation(description: "the held write failed on terminate")
        let requestTask = Task {
            defer { failed.fulfill() }
            do {
                _ = try await client.sendRequest(
                    method: "test/epipe-in-teardown", params: payload, timeout: allowance)
                XCTFail("The request returned an answer the agent never sent")
            } catch {
                trace.recordFailure(error)
            }
        }
        trackedTasks.append(requestTask)

        await waitForReadablePipe(agentIn.fileHandleForReading)

        // Enter the teardown hold and close the read end of stdin so the
        // blocked write hits EPIPE on ACPStdinWriter's serial queue ahead of
        // the 0-byte probe before `terminate()` publishes `onClosed`.
        let manager = await client.processManager
        manager.beginWriteShutdownHold()
        let writerCallbackRan = expectation(description: "the EPIPE write completion ran")
        manager.write(Data()) { _ in writerCallbackRan.fulfill() }
        try closeReadHandle(agentIn.fileHandleForReading)
        await fulfillment(of: [writerCallbackRan], timeout: allowance)

        XCTAssertEqual(manager.pendingWriteCount, 1)

        await client.terminate()
        await fulfillment(of: [closed, failed], timeout: allowance)

        try closeWriteHandle(agentOut.fileHandleForWriting)
        await client.terminate()

        XCTAssertEqual(trace.events, ["closed", "failed"])
        XCTAssertEqual(trace.closedCount, 1)
        XCTAssertEqual(trace.closedCountAtFailure, 1)
        XCTAssertFalse(trace.didFailBeforeClose)
        XCTAssertEqual(trace.pendingWriteCountAtClose, 1)
        XCTAssertEqual(trace.expectedIdsAtClose, [.number(1)])
        guard case ClientError.processNotRunning? = trace.recordedError else {
            return XCTFail(
                "Expected processNotRunning, got \(String(describing: trace.recordedError))")
        }
        XCTAssertEqual(manager.pendingWriteCount, 0)
        let bookkeepingCleared = await client.hasEmptyShutdownBookkeeping
        XCTAssertTrue(bookkeepingCleared)
    }
}

private extension Client {
    /// Registers an admitted pending request with its deadline and optional
    /// early-response entry on the actor, invoking `onRegistered` synchronously
    /// once the bookkeeping tables are populated.
    func awaitAdmittedRequest(
        id: RequestId,
        timeout: TimeInterval,
        earlyResponseId: RequestId? = nil,
        onRegistered: @Sendable () -> Void
    ) async throws -> JSONRPCResponse {
        expectedRequestIds.insert(id)
        if let earlyResponseId {
            earlyResponses[earlyResponseId] = JSONRPCResponse(
                id: earlyResponseId, result: nil, error: nil)
        }
        return try await withCheckedThrowingContinuation { continuation in
            pendingRequests[id] = continuation
            let expiry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                Task { await self.failRequest(id: id, error: ClientError.requestTimeout) }
            }
            pendingTimeouts[id] = expiry
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + timeout, execute: expiry)
            onRegistered()
        }
    }

    var hasEmptyShutdownBookkeeping: Bool {
        pendingRequests.isEmpty
            && pendingTimeouts.isEmpty
            && expectedRequestIds.isEmpty
            && earlyResponses.isEmpty
    }
}

private extension ACPProcessManager {
    nonisolated var pendingWriteCount: Int {
        stateLock.withLock { pendingWrites.count }
    }
}
