#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Thread-safe cancellation only; run/free are confined to the recognition queue.
@interface GGWhisperCancellation : NSObject
- (void)cancel;
- (BOOL)isCancelled;
@end

/// A token may be only PART of a UTF-8 character. Do not decode it in isolation.
@interface GGWhisperToken : NSObject
@property (nonatomic, readonly) NSData *bytes;
@property (nonatomic, readonly) double start;
@property (nonatomic, readonly) double end;
@property (nonatomic, readonly) float probability;
@end

@interface GGWhisperResult : NSObject
@property (nonatomic, readonly) NSArray<GGWhisperToken *> *tokens;
@property (nonatomic, readonly) NSString *language;
@end

/// PCM is mono Float32 at 16 kHz, bounded to five minutes. Never uploads or logs text.
FOUNDATION_EXPORT GGWhisperResult * _Nullable GGWhisperRun(NSString *modelPath,
    NSData *pcm, GGWhisperCancellation *cancellation);

NS_ASSUME_NONNULL_END
