// Compiled into TelegramCore (filegroup //FlashGram/GGHooks:TelegramCoreHookSources) and into the host tests of //FlashGram/Features/Shared.

/// How many of the mentions seen here the server still counts, when it counts `count` in all and `members` of them are
/// known to be unseen here. When they do not all fit, it has read the oldest ones since (another device, a deleted
/// message, «read all»). Nothing is known when the server's count is a fresh start (`members` nil).
func ggSeenMentionsStillCounted(count: Int, seen: Int, members: Int?) -> Int {
    return max(0, min(seen, count - (members ?? 0)))
}
