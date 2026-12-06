#import <Foundation/Foundation.h>

#import <FFMpegBinding/FFMpegAVSampleFormat.h>

NS_ASSUME_NONNULL_BEGIN

@class FFMpegAVFrame;

@interface FFMpegSWResample : NSObject

- (instancetype)initWithSourceChannelCount:(NSInteger)sourceChannelCount sourceSampleRate:(NSInteger)sourceSampleRate sourceSampleFormat:(enum FFMpegAVSampleFormat)sourceSampleFormat destinationChannelCount:(NSInteger)destinationChannelCount destinationSampleRate:(NSInteger)destinationSampleRate destinationSampleFormat:(enum FFMpegAVSampleFormat)destinationSampleFormat;
- (NSData * _Nullable)resample:(FFMpegAVFrame *)frame;
// nil result = error, empty data = buffered/no output. nil input drains the low-pass filter tail.
// Rejects format changes instead of silently dropping buffered samples on a context reset.
- (NSData * _Nullable)resampleOfflineFrame:(FFMpegAVFrame * _Nullable)frame NS_SWIFT_NAME(resampleOffline(_:));

@end

NS_ASSUME_NONNULL_END
