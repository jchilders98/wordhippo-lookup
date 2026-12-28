import Foundation

/// One in-flight lookup. All mutable state is touched on the client's serial delegate queue;
/// `cancel()` may be called from any thread.
final class LookupJob {
    fileprivate let parser: ResultStreamParser
    fileprivate var task: URLSessionDataTask?
    fileprivate var all: [ResultEvent] = []
    fileprivate var finished = false
    fileprivate var statusCode = 200
    fileprivate var errorBody = Data()
    fileprivate let onEvents: ([ResultEvent]) -> Void
    fileprivate let onFinish: (Result<[ResultEvent], Error>) -> Void

    private let lock = NSLock()
    private var cancelledFlag = false

    fileprivate init(tab: LookupTab,
                     onEvents: @escaping ([ResultEvent]) -> Void,
                     onFinish: @escaping (Result<[ResultEvent], Error>) -> Void) {
        parser = ResultStreamParser(tab: tab)
        self.onEvents = onEvents
        self.onFinish = onFinish
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledFlag
    }

    func cancel() {
        lock.lock(); cancelledFlag = true; lock.unlock()
        task?.cancel()
    }
}

/// Streams wordhippo.com pages with a URLSession data delegate. URLSession decompresses (gzip)
/// on the fly and hands us chunks as they arrive; each chunk goes straight into the incremental
/// parser, and the resulting events are posted to the main queue immediately.
final class WordHippoClient: NSObject, URLSessionDataDelegate {
    private var session: URLSession!
    private let queue: OperationQueue
    private var jobs: [Int: LookupJob] = [:]
    private let lock = NSLock()

    override init() {
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 40
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml",
            "Accept-Language": "en-US,en;q=0.9",
            "Accept-Encoding": "gzip, deflate"
        ]
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
    }

    /// Opens the TLS/HTTP connection ahead of time so the first real lookup skips the handshake.
    func prewarm() {
        guard let url = URL(string: "https://www.wordhippo.com/") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        session.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// Starts streaming. Callbacks are delivered on the main queue and are dropped if the job was cancelled.
    @discardableResult
    func lookup(word: String,
                tab: LookupTab,
                onEvents: @escaping ([ResultEvent]) -> Void,
                onFinish: @escaping (Result<[ResultEvent], Error>) -> Void) -> LookupJob {
        let job = LookupJob(tab: tab, onEvents: onEvents, onFinish: onFinish)
        let task = session.dataTask(with: URLRequest(url: WordUtil.url(word: word, tab: tab)))
        job.task = task
        lock.lock(); jobs[task.taskIdentifier] = job; lock.unlock()
        task.resume()
        return job
    }

    private func job(for task: URLSessionTask) -> LookupJob? {
        lock.lock(); defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    private func complete(_ job: LookupJob, _ result: Result<[ResultEvent], Error>) {
        guard !job.finished else { return }
        job.finished = true
        guard !job.isCancelled else { return }
        DispatchQueue.main.async {
            if !job.isCancelled { job.onFinish(result) }
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, let job = job(for: dataTask) {
            job.statusCode = http.statusCode
        }
        // Keep the body of a non-200 so a Turnstile interstitial can be recognized.
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(for: dataTask), !job.finished, !job.isCancelled else { return }
        if job.statusCode != 200 {
            job.errorBody.append(data)
            return
        }
        let events = job.parser.feed(data)
        if !events.isEmpty {
            job.all.append(contentsOf: events)
            DispatchQueue.main.async {
                if !job.isCancelled { job.onEvents(events) }
            }
        }
        if job.parser.finished {
            // Everything we need has arrived (e.g. the rhymes page is 1.2 MB, of which we want the first part).
            complete(job, .success(job.all))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let j = job else { return }
        if j.statusCode != 200 {
            if WordHippoChallenge.isChallenge(status: j.statusCode, data: j.errorBody) {
                complete(j, .failure(LookupError.challenge))
            } else {
                complete(j, .failure(LookupError.http(j.statusCode)))
            }
        } else if let error = error {
            complete(j, .failure(error))
        } else {
            complete(j, .success(j.all))
        }
    }
}
