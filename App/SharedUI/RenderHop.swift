import Observation
import SwiftUI

/// Waits until a state change is on screen: `next()` bumps `tick`, and the view's `.task(id: hop.tick)` (see
/// `renderHop(_:)`) runs once SwiftUI has updated the view for it, which lets `next()` go on. Used by the WebDAV form
/// to empty its password field before it saves (see `AddWebDAVView`), without guessing a delay. If the view goes away
/// first, waiting ends too.
@MainActor @Observable
final class RenderHop {
    private(set) var tick = 0
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Returns once the view has been updated for everything changed before this call.
    func next() async {
        tick += 1
        await withCheckedContinuation { waiting.append($0) }
        await Task.yield()
    }

    /// The view was updated (or went away): whoever waits goes on.
    func rendered() {
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }
}

extension View {
    /// Lets `hop.next()` know when this view has been updated.
    func renderHop(_ hop: RenderHop) -> some View {
        task(id: hop.tick) { hop.rendered() }
            .onDisappear { hop.rendered() }
    }
}
