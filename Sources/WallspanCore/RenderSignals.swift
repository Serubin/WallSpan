// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Darwin
import Dispatch
import Foundation

/// Kills every render child on a stop signal, then lets the caller end the process: a child
/// leads its own process group, so only its parent can stop it.
public enum RenderSignals {
    /// How long main may take to run `onStop` before the process is ended regardless.
    static let fallbackDelay: TimeInterval = 2

    private static let stateLock = NSLock()
    private static var signalled: Int32?

    /// The first stop signal received, for a caller that sees its render fail first.
    public static var stoppedBy: Int32? {
        stateLock.lock(); defer { stateLock.unlock() }
        return signalled
    }

    public final class Token {
        private let lock = NSLock()
        private var sources: [DispatchSourceSignal] = []
        private var previous: [Int32: sigaction] = [:]
        private var fallback: DispatchWorkItem?
        private var cancelled = false

        fileprivate func add(_ source: DispatchSourceSignal, signal: Int32, previous old: sigaction) {
            lock.lock(); defer { lock.unlock() }
            sources.append(source)
            previous[signal] = old
        }

        /// Arms the fallback once; later signals leave it as it is.
        fileprivate func armFallback(_ signal: Int32) {
            lock.lock(); defer { lock.unlock() }
            guard fallback == nil, !cancelled else { return }
            let item = DispatchWorkItem { _exit(128 + signal) }
            fallback = item
            DispatchQueue.global().asyncAfter(deadline: .now() + RenderSignals.fallbackDelay, execute: item)
        }

        fileprivate func disarmFallback() {
            lock.lock(); defer { lock.unlock() }
            fallback?.cancel()
        }

        /// Stops listening, disarms the fallback and puts back the dispositions it replaced.
        public func cancel() {
            lock.lock()
            cancelled = true
            fallback?.cancel()
            let sources = self.sources, previous = self.previous
            self.sources = []; self.previous = [:]
            lock.unlock()
            for s in sources { s.cancel() }
            for (signal, var old) in previous { sigaction(signal, &old, nil) }
            stateLock.lock(); signalled = nil; stateLock.unlock()
        }
    }

    /// On any of `signals`: records it, kills every render child, then runs `onStop` on the
    /// main queue. The process is ended anyway if main has not run `onStop` in time.
    public static func install(
        _ signals: [Int32], onStop: @escaping (Int32) -> Void
    ) -> Token {
        let token = Token()
        let queue = DispatchQueue(label: "wallspan.stop-signals")
        for signo in signals {
            let source = DispatchSource.makeSignalSource(signal: signo, queue: queue)
            source.setEventHandler { [weak token] in
                stateLock.lock()
                if signalled == nil { signalled = signo }
                stateLock.unlock()
                token?.armFallback(signo)
                RenderCancellation.killAllChildren()
                DispatchQueue.main.async {
                    onStop(signo)
                    token?.disarmFallback()
                }
            }
            source.resume()
            var ignore = sigaction(), old = sigaction()
            ignore.__sigaction_u.__sa_handler = SIG_IGN
            sigaction(signo, &ignore, &old)
            token.add(source, signal: signo, previous: old)
        }
        return token
    }
}
