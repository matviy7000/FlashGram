import Foundation

/// Confined to the media player's queue. Repeated stop callers share the same
/// renderer acknowledgement; no caller completes merely because stop was queued.
final class MediaPlayerStopState {
    private var started = false
    private var finished = false
    private var completions: [() -> Void] = []

    var isStopped: Bool { self.started }

    func stop(request: (@escaping () -> Void) -> Void, completion: (() -> Void)? = nil) {
        if self.finished { completion?(); return }
        if let completion { self.completions.append(completion) }
        guard !self.started else { return }
        self.started = true
        request { [self] in
            guard !self.finished else { return }
            self.finished = true
            let completions = self.completions
            self.completions = []
            for completion in completions { completion() }
        }
    }
}
