// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// One download's files and checks. It owns both temporary files and removes them on every
/// exit path; the only thing that ever reaches the destination is a verified HEIC, renamed.
final class SystemDownloadPipeline {
    typealias Failure = SystemDownload.Failure

    enum Stage { case hashing, extracting, checkingHEIC, beforeRename, installed }

    let offer: SystemDownload.Offer
    /// Called at the start of each stage; tests use it to cancel at an exact point.
    var stageHook: ((Stage) -> Void)?
    var capacity: (URL) -> Int64? = SystemDownloadPipeline.availableCapacity
    /// Called at each cancellation check inside the hash and unpack loops; tests cancel from it.
    var loopHook: (() -> Void)?

    private let lock = NSLock()
    private var cancelled = false
    private var descriptor: Int32 = -1
    private(set) var received = 0
    private let zipPath: String
    private let heicPath: String

    init(offer: SystemDownload.Offer) {
        self.offer = offer
        let stem = "\(offer.folder.path)/.\(offer.assetID)\(SystemDownload.tempMarker)\(UUID().uuidString)"
        zipPath = stem + ".zip"
        heicPath = stem + ".heic"
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    static func availableCapacity(_ folder: URL) -> Int64? {
        (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    // MARK: - receiving

    /// Checks the folder and the disk, then opens the zip temp file.
    func begin() throws {
        do {
            let folder = offer.folder
            try SystemDownload.prepareFolder(folder)
            SystemDownload.sweep(folder: folder)
            if let free = capacity(folder), free < Int64(2 * offer.size + (256 << 20)) {
                throw Failure.refused(
                    "Not enough free disk space for \(offer.assetID). It needs about "
                    + "\(2 * offer.size / 1_000_000 + 256) MB while it unpacks.")
            }
            descriptor = open(zipPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw Self.writeFailure(errno) }
        } catch {
            abort()
            throw error
        }
    }

    func append(_ data: Data) throws {
        if isCancelled { throw Failure.cancelled }
        guard received + data.count <= offer.size else {
            throw Failure.refused("Apple's server sent more than the catalogue says, so it was stopped.")
        }
        try data.withUnsafeBytes { try Self.writeAll(descriptor, $0) }
        received += data.count
    }

    /// For a transfer that failed or was cancelled before `verifyAndInstall`.
    func abort() { cleanup() }

    // MARK: - verifying

    /// Hash, unpack, check and install. Throws on any refusal; leaves nothing behind either way.
    func verifyAndInstall() throws {
        defer { cleanup() }
        closeZip()
        try enter(.hashing)
        let zip = URL(fileURLWithPath: zipPath)
        guard received == offer.size, fileSize(zipPath) == offer.size else {
            throw Failure.refused("The download is not the size the catalogue lists, so it was not used.")
        }
        guard try SystemDownload.sha1(of: zip, isCancelled: loopCancelled) == offer.sha1 else {
            throw Failure.refused("The download does not match the catalogue's checksum, so it was not used.")
        }

        try enter(.extracting)
        let archive = try Data(contentsOf: zip, options: .alwaysMapped)
        try archive.withUnsafeBytes { raw in
            let entries = try SystemDownload.parseArchive(raw, assetID: offer.assetID)
            var plist = Data()
            try SystemDownload.extract(entries.plist, from: raw, isCancelled: loopCancelled) {
                plist.append(contentsOf: $0)
            }
            try SystemDownload.checkInfoPlist(plist, assetID: offer.assetID)

            let out = open(heicPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard out >= 0 else { throw Self.writeFailure(errno) }
            defer { close(out) }
            try SystemDownload.extract(entries.heic, from: raw, isCancelled: loopCancelled) {
                try Self.writeAll(out, $0)
            }
            guard fchmod(out, 0o644) == 0, fsync(out) == 0 else { throw Self.writeFailure(errno) }
        }

        try enter(.checkingHEIC)
        try SystemDownload.validateHEIC(at: URL(fileURLWithPath: heicPath))

        try enter(.beforeRename)
        try commit()
        stageHook?(.installed)
    }

    /// Cancel takes the same lock, so a cancel and the rename cannot both win.
    private func commit() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw Failure.cancelled }
        unlink(zipPath)
        guard rename(heicPath, offer.destination.path) == 0 else { throw Self.writeFailure(errno) }
    }

    private func loopCancelled() -> Bool {
        loopHook?()
        return isCancelled
    }

    private func enter(_ stage: Stage) throws {
        stageHook?(stage)
        if isCancelled { throw Failure.cancelled }
    }

    private func closeZip() {
        lock.lock()
        defer { lock.unlock() }
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }

    private func cleanup() {
        closeZip()
        unlink(zipPath)
        unlink(heicPath)
    }

    private func fileSize(_ path: String) -> Int {
        var info = stat()
        return stat(path, &info) == 0 ? Int(info.st_size) : -1
    }

    // MARK: - writing

    private static func writeAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw writeFailure(errno)
            }
            offset += written
        }
    }

    private static func writeFailure(_ code: Int32) -> Failure {
        code == ENOSPC
            ? Failure.refused("The disk is full, so the download was stopped and removed.")
            : Failure.refused("Could not write the download: \(String(cString: strerror(code))).")
    }
}

/// Runs downloads over https from Apple's CDN into a `SystemDownloadPipeline`. One at a time
/// is the caller's rule; each `start` is independent.
final class SystemDownloader {
    enum Event: Equatable {
        case progress(Double)
        case verifying
    }

    let configuration: URLSessionConfiguration
    var capacity: (URL) -> Int64? = SystemDownloadPipeline.availableCapacity
    var stageHook: ((SystemDownloadPipeline.Stage) -> Void)?
    private let work = DispatchQueue(label: "net.serubin.wallspan.download", qos: .utility)

    init(configuration: URLSessionConfiguration = SystemDownloader.defaultConfiguration()) {
        self.configuration = configuration
    }

    static func defaultConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 30 * 60
        config.httpAdditionalHeaders = [
            "User-Agent": "Wallspan", "Accept-Language": "en", "Accept-Encoding": "identity",
        ]
        return config
    }

    /// `completion` runs once, on a background queue, after every temporary file is gone.
    func start(
        _ offer: SystemDownload.Offer,
        onEvent: @escaping (Event) -> Void,
        completion: @escaping (Result<Void, SystemDownload.Failure>) -> Void
    ) -> Transfer {
        let pipeline = SystemDownloadPipeline(offer: offer)
        pipeline.capacity = capacity
        pipeline.stageHook = stageHook
        let transfer = Transfer(
            offer: offer, pipeline: pipeline, configuration: configuration, work: work,
            onEvent: onEvent, completion: completion)
        transfer.start()
        return transfer
    }

    final class Transfer: NSObject, URLSessionDataDelegate {
        private let offer: SystemDownload.Offer
        private let pipeline: SystemDownloadPipeline
        private let configuration: URLSessionConfiguration
        private let work: DispatchQueue
        private let onEvent: (Event) -> Void
        private let completion: (Result<Void, SystemDownload.Failure>) -> Void

        private let lock = NSLock()
        private let finished = DispatchGroup()
        private var task: URLSessionDataTask?
        private var session: URLSession?
        private var failure: SystemDownload.Failure?
        private var didFinish = false
        private var lastPercent = -1

        init(offer: SystemDownload.Offer, pipeline: SystemDownloadPipeline,
             configuration: URLSessionConfiguration, work: DispatchQueue,
             onEvent: @escaping (Event) -> Void,
             completion: @escaping (Result<Void, SystemDownload.Failure>) -> Void) {
            self.offer = offer
            self.pipeline = pipeline
            self.configuration = configuration
            self.work = work
            self.onEvent = onEvent
            self.completion = completion
        }

        fileprivate func start() {
            finished.enter()
            work.async {
                do { try self.pipeline.begin() } catch {
                    self.finish(.failure(error as? SystemDownload.Failure
                        ?? .refused(error.localizedDescription)))
                    return
                }
                if self.pipeline.isCancelled {
                    self.pipeline.abort()
                    self.finish(.failure(.cancelled))
                    return
                }
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(
                    configuration: self.configuration, delegate: self, delegateQueue: queue)
                var request = URLRequest(url: self.offer.url)
                request.httpMethod = "GET"
                let task = session.dataTask(with: request)
                self.lock.lock()
                self.session = session
                self.task = task
                self.lock.unlock()
                task.resume()
                if self.pipeline.isCancelled { task.cancel() }
            }
        }

        /// Stops the transfer or the verification; both clean up their own files.
        func cancel() {
            pipeline.cancel()
            lock.lock()
            let task = self.task
            lock.unlock()
            task?.cancel()
        }

        /// For quitting: cancels, then waits for the cleanup to finish, up to `timeout`.
        func cancelAndWait(timeout: TimeInterval) {
            cancel()
            _ = finished.wait(timeout: .now() + timeout)
        }

        private func fail(_ reason: SystemDownload.Failure) {
            lock.lock()
            if failure == nil { failure = reason }
            let task = self.task
            lock.unlock()
            task?.cancel()
        }

        private func finish(_ result: Result<Void, SystemDownload.Failure>) {
            lock.lock()
            guard !didFinish else { lock.unlock(); return }
            didFinish = true
            let session = self.session
            lock.unlock()
            session?.invalidateAndCancel()
            finished.leave()
            completion(result)
        }

        // MARK: URLSessionDataDelegate

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = request.url, SystemDownload.isAllowedURL(url) else {
                fail(.refused("Apple's server redirected somewhere other than "
                    + "\(SystemDownload.host) over https, so the download was refused."))
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                fail(.refused("Apple's server answered \(code) instead of the file."))
                completionHandler(.cancel)
                return
            }
            if let url = response.url, !SystemDownload.isAllowedURL(url) {
                fail(.refused("The answer did not come from \(SystemDownload.host) over https."))
                completionHandler(.cancel)
                return
            }
            if response.expectedContentLength >= 0, response.expectedContentLength != Int64(offer.size) {
                fail(.refused("Apple's server reports a different size than the catalogue lists."))
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            let stopped = failure != nil
            lock.unlock()
            guard !stopped else { return }
            do { try pipeline.append(data) } catch {
                fail(error as? SystemDownload.Failure ?? .refused(error.localizedDescription))
                return
            }
            let percent = pipeline.received * 100 / offer.size
            if percent != lastPercent {
                lastPercent = percent
                onEvent(.progress(Double(pipeline.received) / Double(offer.size)))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let recorded = failure
            lock.unlock()

            let reason: SystemDownload.Failure?
            if let recorded {
                reason = recorded
            } else if let error {
                reason = pipeline.isCancelled
                    ? .cancelled
                    : .refused("Could not reach Apple's server: \(error.localizedDescription)")
            } else if pipeline.received != offer.size {
                reason = .refused("The download ended early.")
            } else {
                reason = nil
            }
            if let reason {
                pipeline.abort()
                finish(.failure(reason))
                return
            }

            onEvent(.verifying)
            work.async {
                do {
                    try self.pipeline.verifyAndInstall()
                    self.finish(.success(()))
                } catch {
                    self.finish(.failure(error as? SystemDownload.Failure
                        ?? .refused(error.localizedDescription)))
                }
            }
        }
    }
}
