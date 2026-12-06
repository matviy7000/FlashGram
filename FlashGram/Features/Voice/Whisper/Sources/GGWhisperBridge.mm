#import <GGWhisperBridge/GGWhisperBridge.h>
#include "whisper.h"
#include "aneforge/whisper-aneforge.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <os/proc.h>
#include <vector>

// Upstream v1.9.5 references these even in a CPU build. No ANEForge implementation,
// environment-selected encoder, private Apple framework or runtime shim is linked.
extern "C" whisper_aneforge_context *whisper_aneforge_init(const char *) { return nullptr; }
extern "C" void whisper_aneforge_encode(whisper_aneforge_context *, int64_t, int64_t, const float *, float *) {}
extern "C" void whisper_aneforge_free(whisper_aneforge_context *) {}

@implementation GGWhisperCancellation {
    std::atomic<bool> _cancelled;
}
- (instancetype)init {
    self = [super init];
    if (self) { _cancelled.store(false); }
    return self;
}
- (void)cancel { _cancelled.store(true); }
- (BOOL)isCancelled { return _cancelled.load(); }
@end

@interface GGWhisperToken ()
@property (nonatomic, readwrite) NSData *bytes;
@property (nonatomic, readwrite) double start;
@property (nonatomic, readwrite) double end;
@property (nonatomic, readwrite) float probability;
@end
@implementation GGWhisperToken
@end

@interface GGWhisperResult ()
@property (nonatomic, readwrite) NSArray<GGWhisperToken *> *tokens;
@property (nonatomic, readwrite) NSString *language;
@end
@implementation GGWhisperResult
@end

static bool ggWhisperAbort(void *data) {
    return [(__bridge GGWhisperCancellation *)data isCancelled];
}
static bool ggWhisperEncoderBegin(whisper_context *, whisper_state *, void *data) {
    return !ggWhisperAbort(data);
}

GGWhisperResult *GGWhisperRun(NSString *modelPath, NSData *pcm, GGWhisperCancellation *cancellation) {
    if (cancellation.isCancelled || pcm.length == 0 || pcm.length % sizeof(float) != 0 ||
        pcm.length / sizeof(float) > 16000 * 300) {
        return nil;
    }
#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
    // Include headroom for the model, its decoder workspace and the app while inference runs.
    if (os_proc_available_memory() < 850ULL * 1024 * 1024) { return nil; }
#endif
    const int count = (int)(pcm.length / sizeof(float));
    // NSData does not promise float alignment. Own an aligned, finite PCM buffer before
    // handing it to ggml (also protects against a mutable caller changing it during inference).
    std::vector<float> samples(count);
    memcpy(samples.data(), pcm.bytes, pcm.length);
    for (int index = 0; index < count; index++) {
        if (!std::isfinite(samples[index]) || std::abs(samples[index]) > 1.0f ||
            ((index % 4096) == 0 && cancellation.isCancelled)) { return nil; }
    }
    // whisper/ggml logging is process-global. Silence it before creating a context:
    // even an error must not dump a transcript or token ids to diagnostics.
    static std::once_flag logging;
    std::call_once(logging, [] {
        whisper_log_set([](enum ggml_log_level, const char *, void *) {}, nullptr);
        ggml_log_set([](enum ggml_log_level, const char *, void *) {}, nullptr);
    });
    auto contextParams = whisper_context_default_params();
    contextParams.use_gpu = false;
    contextParams.flash_attn = false;
    auto context = std::unique_ptr<whisper_context, decltype(&whisper_free)>(
        whisper_init_from_file_with_params(modelPath.fileSystemRepresentation, contextParams), whisper_free);
    if (!context || cancellation.isCancelled || !whisper_is_multilingual(context.get())) {
        return nil;
    }
    auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.n_threads = (int)std::max((NSInteger)1, std::min((NSInteger)4, (NSInteger)NSProcessInfo.processInfo.activeProcessorCount - 1));
    params.language = nullptr; // autodetect all languages supported by this multilingual model
    params.detect_language = false; // true would return after detection WITHOUT transcribing
    params.translate = false; // Whisper's translate only targets English, not the user's language
    params.no_context = true;
    params.token_timestamps = true;
    params.print_special = false;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.suppress_nst = true;
    params.abort_callback = ggWhisperAbort;
    params.abort_callback_user_data = (__bridge void *)cancellation;
    params.encoder_begin_callback = ggWhisperEncoderBegin;
    params.encoder_begin_callback_user_data = (__bridge void *)cancellation;
    if (whisper_full(context.get(), params, samples.data(), count) != 0 || cancellation.isCancelled) {
        return nil;
    }
    const double duration = (double)count / 16000.0;
    NSMutableArray<GGWhisperToken *> *tokens = [NSMutableArray array];
    NSUInteger byteCount = 0;
    for (int segment = 0; segment < whisper_full_n_segments(context.get()); segment++) {
        for (int index = 0; index < whisper_full_n_tokens(context.get(), segment); index++) {
            const auto tokenData = whisper_full_get_token_data(context.get(), segment, index);
            if (tokenData.id >= whisper_token_eot(context.get())) { continue; }
            const char *text = whisper_full_get_token_text(context.get(), segment, index);
            if (!text) { continue; }
            const size_t remaining = 256 * 1024 - byteCount;
            const size_t length = strnlen(text, remaining + 1);
            if (length > remaining || tokens.count >= 32768 || cancellation.isCancelled) { return nil; }
            byteCount += length;
            GGWhisperToken *token = [[GGWhisperToken alloc] init];
            token.bytes = [NSData dataWithBytes:text length:length];
            if (tokenData.t0 < 0 || tokenData.t1 < tokenData.t0) {
                token.start = -1;
                token.end = -1;
            } else {
                token.start = std::min(duration, (double)tokenData.t0 / 100.0);
                token.end = std::min(duration, (double)tokenData.t1 / 100.0);
            }
            token.probability = std::isfinite(tokenData.p) ? std::clamp(tokenData.p, 0.0f, 1.0f) : 0.0f;
            [tokens addObject:token];
        }
    }
    const char *language = whisper_lang_str(whisper_full_lang_id(context.get()));
    if (!language || cancellation.isCancelled) { return nil; }
    GGWhisperResult *result = [[GGWhisperResult alloc] init];
    result.tokens = tokens;
    result.language = [NSString stringWithUTF8String:language];
    return result;
}
