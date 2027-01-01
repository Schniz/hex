import Foundation

/// A large model file downloaded to a `.partial` that a later try resumes with a `Range`
/// request. The caller checks the finished file's size and SHA-256.
nonisolated enum ResumableDownload {
    enum Failure: Error, Equatable {
        case badStatus(Int)
        case sizeMismatch(got: Int64, expected: Int64)
    }

    static func fetch(
        _ url: URL,
        to partial: URL,
        bytes: Int64,
        session: URLSession = .shared,
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws {
        let offset = CleanupV3ModelStore.fileSize(of: partial) ?? 0
        guard offset < bytes else {
            progress(bytes, bytes)
            return
        }
        var request = URLRequest(url: url)
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let writer = ResumableDownloadWriter(url: partial, offset: offset, expected: bytes, progress: progress)
        try await writer.run(request, session: session)
    }
}

private nonisolated final class ResumableDownloadWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private let offset: Int64
    private let expected: Int64
    private let progress: @Sendable (Int64, Int64) -> Void
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var lastReported: Int64 = -1
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    init(url: URL, offset: Int64, expected: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.url = url
        self.offset = offset
        self.expected = expected
        self.progress = progress
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
    }

    func run(_ request: URLRequest, session: URLSession) async throws {
        let task = session.dataTask(with: request)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? (response.url?.isFileURL == true ? 200 : 0)
        let opened: (Bool, Int64) = lock.withLock {
            guard status == 200 || status == 206, let handle = try? FileHandle(forWritingTo: url) else {
                failure = ResumableDownload.Failure.badStatus(status)
                return (false, 0)
            }
            let start = status == 206 ? offset : 0
            try? handle.truncate(atOffset: UInt64(start))
            _ = try? handle.seekToEnd()
            written = start
            lastReported = start
            self.handle = handle
            return (true, start)
        }
        if opened.0 && opened.1 > 0 {
            progress(opened.1, expected)
        }
        completionHandler(opened.0 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let report: Int64? = lock.withLock {
            guard let handle else { return nil }
            let next = written + Int64(data.count)
            guard next <= expected else {
                failure = ResumableDownload.Failure.sizeMismatch(got: next, expected: expected)
                dataTask.cancel()
                return nil
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                failure = error
                dataTask.cancel()
                return nil
            }
            written = next
            let step = max(Int64(1), expected / 200)
            guard written - lastReported >= step || written == expected else { return nil }
            lastReported = written
            return written
        }
        if let report {
            progress(report, expected)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, result): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
            try? handle?.close()
            handle = nil
            let continuation = self.continuation
            self.continuation = nil
            return (continuation, failure ?? error)
        }
        if let result {
            continuation?.resume(throwing: result)
        } else {
            continuation?.resume()
        }
    }
}

