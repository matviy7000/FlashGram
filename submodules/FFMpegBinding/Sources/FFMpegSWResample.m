#import <FFMpegBinding/FFMpegSWResample.h>

#import <FFMpegBinding/FFMpegAVFrame.h>

#import "libavformat/avformat.h"
#import "libavcodec/avcodec.h"
#import "libswresample/swresample.h"

@interface FFMpegSWResample () {
    int _sourceSampleRate;
    FFMpegAVSampleFormat _sourceSampleFormat;
    int _destinationChannelCount;
    int _destinationSampleRate;
    FFMpegAVSampleFormat _destinationSampleFormat;

    int _currentSourceChannelCount;

    SwrContext *_context;
    NSUInteger _ratio;
    void *_buffer;
    int _bufferSize;
}

@end

@implementation FFMpegSWResample

- (NSData * _Nullable)resampleOfflineFrame:(FFMpegAVFrame * _Nullable)frame {
    AVFrame *input = frame ? (AVFrame *)[frame impl] : NULL;
    if (_sourceSampleRate <= 0 || _destinationSampleRate <= 0 || _destinationChannelCount <= 0
        || _destinationChannelCount > 2 || _destinationSampleFormat != FFMPEG_AV_SAMPLE_FMT_S16) {
        return nil;
    }
    if (input) {
#if LIBAVFORMAT_VERSION_MAJOR >= 59
        int channels = input->ch_layout.nb_channels;
#else
        int channels = input->channels;
#endif
        if (channels <= 0 || channels > 64 || input->nb_samples < 0
            || input->nb_samples > 8 * 1024 * 1024
            || input->format != (int)_sourceSampleFormat
            || (input->sample_rate > 0 && input->sample_rate != _sourceSampleRate)
            || (_currentSourceChannelCount != -1 && channels != _currentSourceChannelCount)) {
            return nil;
        }
        if (_currentSourceChannelCount == -1) {
            [self resetContextForChannelCount:channels];
        }
    }
    if (!_context || !swr_is_initialized(_context)) {
        return nil;
    }
    // swr_get_out_samples includes buffered samples and the rate conversion; an integer ratio does not.
    int capacity = swr_get_out_samples(_context, input ? input->nb_samples : 0);
    if (capacity < 0 || capacity > 8 * 1024 * 1024) {
        return nil;
    }
    capacity = MAX(1, capacity);
    int bytes = av_samples_get_buffer_size(NULL, _destinationChannelCount, capacity, AV_SAMPLE_FMT_S16, 1);
    if (bytes <= 0) {
        return nil;
    }
    if (!_buffer || _bufferSize < bytes) {
        void *newBuffer = realloc(_buffer, bytes);
        if (!newBuffer) {
            return nil;
        }
        _buffer = newBuffer;
        _bufferSize = bytes;
    }
    uint8_t *output[2] = { _buffer, NULL };
    int count = swr_convert(_context, output, capacity,
        input ? (const uint8_t **)input->extended_data : NULL, input ? input->nb_samples : 0);
    if (count < 0) {
        return nil;
    }
    return [NSData dataWithBytes:_buffer length:(NSUInteger)count * _destinationChannelCount * 2];
}

- (instancetype)initWithSourceChannelCount:(NSInteger)sourceChannelCount sourceSampleRate:(NSInteger)sourceSampleRate sourceSampleFormat:(enum FFMpegAVSampleFormat)sourceSampleFormat destinationChannelCount:(NSInteger)destinationChannelCount destinationSampleRate:(NSInteger)destinationSampleRate destinationSampleFormat:(enum FFMpegAVSampleFormat)destinationSampleFormat {
    self = [super init];
    if (self != nil) {
        _sourceSampleRate = (int)sourceSampleRate;
        _sourceSampleFormat = sourceSampleFormat;
        _destinationChannelCount = (int)destinationChannelCount;
        _destinationSampleRate = (int)destinationSampleRate;
        _destinationSampleFormat = destinationSampleFormat;

        _currentSourceChannelCount = -1;
    }
    return self;
}

- (void)dealloc {
    if (_context) {
        swr_free(&_context);
    }
    if (_buffer) {
        free(_buffer);
    }
}

- (void)resetContextForChannelCount:(int)channelCount {
    if (_context) {
        swr_free(&_context);
        _context = NULL;
    }
    
    #if LIBAVFORMAT_VERSION_MAJOR >= 59
    AVChannelLayout channelLayoutIn;
    av_channel_layout_default(&channelLayoutIn, channelCount);
    
    AVChannelLayout channelLayoutOut;
    av_channel_layout_default(&channelLayoutOut, _destinationChannelCount);
    
    if (swr_alloc_set_opts2(
        &_context,
        &channelLayoutOut,
        (enum AVSampleFormat)_destinationSampleFormat,
        (int)_destinationSampleRate,
        &channelLayoutIn,
        (enum AVSampleFormat)_sourceSampleFormat,
        (int)_sourceSampleRate,
        0,
        NULL
    ) != 0) {
        av_channel_layout_uninit(&channelLayoutIn);
        av_channel_layout_uninit(&channelLayoutOut);
        return;
    }
    av_channel_layout_uninit(&channelLayoutIn);
    av_channel_layout_uninit(&channelLayoutOut);
    #else
    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Wdeprecated-declarations"
    _context = swr_alloc_set_opts(NULL,
                                  av_get_default_channel_layout((int)_destinationChannelCount),
                                  (enum AVSampleFormat)_destinationSampleFormat,
                                  (int)_destinationSampleRate,
                                  av_get_default_channel_layout(channelCount),
                                  (enum AVSampleFormat)_sourceSampleFormat,
                                  (int)_sourceSampleRate,
                                  0,
                                  NULL);
    #pragma clang diagnostic pop
    #endif
    _currentSourceChannelCount = channelCount;
    _ratio = MAX(1, _destinationSampleRate / MAX(_sourceSampleRate, 1)) * MAX(1, _destinationChannelCount / channelCount) * 2;
    if (_context) {
        if (swr_init(_context) < 0) {
            swr_free(&_context);
        }
    }
}

- (NSData * _Nullable)resample:(FFMpegAVFrame *)frame {
    AVFrame *frameImpl = (AVFrame *)[frame impl];

#if LIBAVFORMAT_VERSION_MAJOR >= 59
    int numChannels = frameImpl->ch_layout.nb_channels;
#else
    int numChannels = frameImpl->channels;
#endif
    if (numChannels != _currentSourceChannelCount) {
        [self resetContextForChannelCount:numChannels];
    }

    if (!_context) {
        return nil;
    }

    int64_t outSamples = (int64_t)frameImpl->nb_samples * (int64_t)_ratio;
    // Cap at 8M samples per frame: ~10× larger than any legitimate codec
    // frame × resample ratio, bounds the per-frame buffer to ~32 MB (s16 stereo),
    // and rejects pathological inputs (e.g. 1 Hz source with a 65 KB FLAC block).
    if (outSamples <= 0 || outSamples > 8 * 1024 * 1024) {
        return nil;
    }

    int bufSize = av_samples_get_buffer_size(NULL,
                                             (int)_destinationChannelCount,
                                             (int)outSamples,
                                             (enum AVSampleFormat)_destinationSampleFormat,
                                             1);
    if (bufSize <= 0) {
        return nil;
    }

    if (!_buffer || _bufferSize < bufSize) {
        void *newBuffer = realloc(_buffer, bufSize);
        if (!newBuffer) {
            return nil;
        }
        _buffer = newBuffer;
        _bufferSize = bufSize;
    }

    Byte *outbuf[2] = { _buffer, 0 };

    int numFrames = swr_convert(_context,
                                outbuf,
                                (int)outSamples,
                                (const uint8_t **)frameImpl->extended_data,
                                frameImpl->nb_samples);
    if (numFrames <= 0) {
        return nil;
    }
    
    return [[NSData alloc] initWithBytes:_buffer length:numFrames * _destinationChannelCount * 2];
}

@end
