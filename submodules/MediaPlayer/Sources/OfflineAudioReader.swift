import Foundation

/// Sequential decoder pump shared by the real FFmpeg adapter and deterministic host regressions.
/// All closures run on the caller's serial decoding queue. No playback reader uses this path.
final class OfflineAudioReader {
    enum Output { case frame(Data), again, ended, failed }
    enum Input { case sent, skipped, ended, failed }
    enum Failure: Error { case cancelled, decoding }
    private enum State { case reading, drainingDecoder, drainingResampler, ended, failed }

    private var state: State = .reading
    private let receive: () -> Output
    private let readAndSend: () -> Input
    private let drainResampler: () -> Data?
    private let isCancelled: () -> Bool

    init(receive: @escaping () -> Output, readAndSend: @escaping () -> Input, drainResampler: @escaping () -> Data?, isCancelled: @escaping () -> Bool) {
        self.receive = receive
        self.readAndSend = readAndSend
        self.drainResampler = drainResampler
        self.isCancelled = isCancelled
    }

    func read() throws -> Data? {
        do {
            while true {
                try self.checkCancellation()
                switch self.state {
                case .ended:
                    return nil
                case .failed:
                    throw Failure.decoding
                case .drainingResampler:
                    guard let tail = self.drainResampler() else { throw Failure.decoding }
                    try self.checkCancellation()
                    if tail.isEmpty { self.state = .ended; return nil }
                    return tail
                case .reading, .drainingDecoder:
                    break
                }
                let output = self.receive()
                try self.checkCancellation()
                switch output {
                case let .frame(data):
                    if !data.isEmpty { return data }
                case .ended:
                    guard self.state == .drainingDecoder else { throw Failure.decoding }
                    self.state = .drainingResampler
                case .failed:
                    throw Failure.decoding
                case .again:
                    // A decoder must not request input after the EOF packet has been accepted.
                    guard self.state == .reading else { throw Failure.decoding }
                    input: while true {
                        try self.checkCancellation()
                        let input = self.readAndSend()
                        try self.checkCancellation()
                        switch input {
                        case .skipped:
                            continue
                        case .sent:
                            break input
                        case .ended:
                            self.state = .drainingDecoder
                            break input
                        case .failed:
                            throw Failure.decoding
                        }
                    }
                }
            }
        } catch {
            self.state = .failed
            throw error
        }
    }

    private func checkCancellation() throws {
        if self.isCancelled() { throw Failure.cancelled }
    }
}
