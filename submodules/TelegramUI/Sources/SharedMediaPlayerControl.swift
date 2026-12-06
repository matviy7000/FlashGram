import Foundation

/// Resolve the actual slot, not a caller's last delivered playback snapshot. Preparation
/// (such as stopping voice playback) can synchronously replace or control that player.
/// Never retarget the command after such a callout. Confined to the main queue.
/// `control` owns its new generation and reports whether that command remained valid.
@discardableResult
func performSharedMediaPlayerControl<Player: AnyObject>(
    currentPlayer: () -> Player?,
    isAuthorized: (Player) -> Bool,
    generation: (Player) -> UUID,
    prepare: () -> Void,
    control: (Player) -> Bool
) -> Bool {
    guard let player = currentPlayer() else { return false }
    let token = generation(player)
    guard isAuthorized(player), currentPlayer() === player, generation(player) == token else { return false }
    prepare()
    guard currentPlayer() === player, generation(player) == token,
          isAuthorized(player), currentPlayer() === player, generation(player) == token else { return false }
    guard control(player) else { return false }
    // A successful SharedMediaPlayer.control advances controlGeneration itself. Its Bool
    // already rejects nested control/invalidation; only slot replacement remains to check.
    return currentPlayer() === player
}
