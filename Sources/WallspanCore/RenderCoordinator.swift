// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Which arrangement the wallpaper on screen was last drawn for, so a layout change carried
/// by a render that never landed is still repaired.
public struct DrawnLayout {
    private var fingerprint: String?

    public init() {}

    public mutating func drew(_ layoutFingerprint: String) { fingerprint = layoutFingerprint }

    /// A commit that failed leaves the desktop on an unknown picture, so nothing counts as drawn.
    public mutating func forget() { fingerprint = nil }

    /// True when an image is on screen, no render is in flight, and it was drawn for another layout.
    public func needsRepair(hasImage: Bool, renderPending: Bool, layout: String) -> Bool {
        hasImage && !renderPending && fingerprint != layout
    }
}

/// Runs renders off the main thread; only the latest request commits, on the main queue.
/// `request`, `cancelCurrent` and `commitEnded` are main-thread calls.
public final class RenderCoordinator<Output> {
    private let queue = DispatchQueue(label: "wallspan.render", qos: .utility)
    private let isCommitting: () -> Bool
    private let log: (String) -> Void

    private var generation = 0
    private var cancellation: RenderCancellation?
    private var pending: Int?
    private var held: (() -> Void)?

    /// `isCommitting` reports whether a commit is running whose read-back drains the main
    /// queue; a completion arriving then is held until `commitEnded()`.
    public init(isCommitting: @escaping () -> Bool, log: @escaping (String) -> Void = { print($0) }) {
        self.isCommitting = isCommitting
        self.log = log
    }

    /// True from `request` until its result is committed, dropped or cancelled.
    public var isRendering: Bool { pending != nil }

    /// Cancels the render in flight and starts `work`. `commit` runs on the main queue with
    /// the result, but only if no newer request or cancel has happened by then.
    public func request(
        work: @escaping (RenderCancellation) throws -> Output,
        commit: @escaping (Result<Output, Error>) -> Void
    ) {
        generation += 1
        let mine = generation, token = RenderCancellation()
        cancellation?.cancel()
        cancellation = token
        pending = mine
        queue.async { [self] in
            let result = Result { try work(token) }
            DispatchQueue.main.async { self.deliver(mine, token, result, commit) }
        }
    }

    /// Cancels the render in flight without starting another.
    public func cancelCurrent() {
        generation += 1
        cancellation?.cancel()
        cancellation = nil
        pending = nil
        held = nil
    }

    /// Called when a commit ends, so a completion held during it is delivered after it.
    public func commitEnded() {
        guard let work = held else { return }
        held = nil
        DispatchQueue.main.async(execute: work)
    }

    private func deliver(
        _ mine: Int, _ token: RenderCancellation, _ result: Result<Output, Error>,
        _ commit: @escaping (Result<Output, Error>) -> Void
    ) {
        guard !RenderCancellation.isStopping else {
            log("stopping; render result dropped")
            return
        }
        guard mine == generation, !token.isCancelled else {
            log("render superseded; result dropped")
            return
        }
        guard !isCommitting() else {
            held = { [self] in deliver(mine, token, result, commit) }
            return
        }
        pending = nil
        commit(result)
    }
}
