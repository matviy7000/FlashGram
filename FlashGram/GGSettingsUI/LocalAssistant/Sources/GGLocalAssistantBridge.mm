#import <GGLocalAssistantBridge/GGLocalAssistantBridge.h>
#include <llama/llama.h>
#include <algorithm>
#include <atomic>
#include <dlfcn.h>
#include <memory>
#include <os/proc.h>
#include <string>
#include <vector>

@implementation GGLocalAssistantCancellation {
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

BOOL GGLocalAssistantIsAvailable(void) {
    if (@available(iOS 16.4, *)) {
        return YES;
    }
    return NO;
}

namespace {
struct Runtime {
    void *handle = nullptr;

#define SYMBOLS(F) \
    F(llama_log_set) F(llama_backend_init) F(llama_model_default_params) \
    F(llama_context_default_params) F(llama_model_load_from_file) F(llama_model_free) \
    F(llama_init_from_model) F(llama_free) F(llama_model_get_vocab) F(llama_tokenize) \
    F(llama_batch_get_one) F(llama_decode) F(llama_vocab_is_eog) F(llama_token_to_piece) \
    F(llama_sampler_chain_default_params) F(llama_sampler_chain_init) F(llama_sampler_chain_add) \
    F(llama_sampler_init_grammar) F(llama_sampler_init_greedy) F(llama_sampler_sample) F(llama_sampler_free)

#define FIELD(symbol) decltype(&::symbol) symbol = nullptr;
    SYMBOLS(FIELD)
#undef FIELD

    Runtime() {
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"llama.framework/llama"];
        if (!path) { return; }
        // Keep llama's GGML in its own framework namespace alongside Whisper's separate backend.
        handle = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_FIRST | RTLD_NOW);
        if (!handle) { return; }
#define LOAD(symbol) \
        symbol = reinterpret_cast<decltype(symbol)>(dlsym(handle, #symbol)); \
        if (!symbol) { dlclose(handle); handle = nullptr; return; }
        SYMBOLS(LOAD)
#undef LOAD
#undef SYMBOLS
        llama_log_set([](enum ggml_log_level, const char *, void *) {}, nullptr);
        llama_backend_init();
    }
};

bool abortGeneration(void *opaque) {
    return [(__bridge GGLocalAssistantCancellation *)opaque isCancelled];
}

constexpr char grammar[] = R"GBNF(
root ::= "{" ws "\"action\"" ws ":" ws (with-value | without-value | questions) ws "}"
with-value ::= "\"set\"" numbered string
without-value ::= action numbered "\"\""
questions ::= ("\"clarify\"" | "\"unavailable\"") ws "," ws "\"index\"" ws ":" ws "0" value-key "\"\""
action ::= "\"find\"" | "\"on\"" | "\"off\"" | "\"up\"" | "\"down\""
numbered ::= ws "," ws "\"index\"" ws ":" ws [1-9] value-key
value-key ::= ws "," ws "\"value\"" ws ":" ws
string ::= "\"" [^"\\\u0000-\u001F]+ "\""
ws ::= [ \t\r\n]*
)GBNF";
}

NSString *GGLocalAssistantRun(NSString *modelPath, NSString *prompt, GGLocalAssistantCancellation *cancellation) {
    if (!GGLocalAssistantIsAvailable() || cancellation.isCancelled || prompt.length == 0 || prompt.length > 10000) { return nil; }
#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
    if (os_proc_available_memory() < 850ULL * 1024 * 1024) { return nil; }
#endif
    static Runtime runtime;
    if (!runtime.handle) { return nil; }
    auto modelParameters = runtime.llama_model_default_params();
    modelParameters.n_gpu_layers = 0;
    modelParameters.use_mmap = true;
    auto model = std::unique_ptr<llama_model, decltype(runtime.llama_model_free)>(
        runtime.llama_model_load_from_file(modelPath.fileSystemRepresentation, modelParameters), runtime.llama_model_free);
    if (!model || cancellation.isCancelled) { return nil; }
    auto contextParameters = runtime.llama_context_default_params();
    contextParameters.n_ctx = 1536;
    contextParameters.n_batch = 256;
    contextParameters.n_threads = 2;
    contextParameters.n_threads_batch = 2;
    contextParameters.abort_callback = abortGeneration;
    contextParameters.abort_callback_data = (__bridge void *)cancellation;
    auto context = std::unique_ptr<llama_context, decltype(runtime.llama_free)>(
        runtime.llama_init_from_model(model.get(), contextParameters), runtime.llama_free);
    if (!context) { return nil; }
    const auto *vocabulary = runtime.llama_model_get_vocab(model.get());
    NSData *utf8 = [prompt dataUsingEncoding:NSUTF8StringEncoding];
    std::vector<llama_token> promptTokens(1408);
    const int count = runtime.llama_tokenize(vocabulary, (const char *)utf8.bytes, (int)utf8.length,
        promptTokens.data(), (int)promptTokens.size(), false, true);
    if (count <= 0) { return nil; }
    for (int position = 0; position < count; position += 256) {
        if (cancellation.isCancelled || runtime.llama_decode(context.get(), runtime.llama_batch_get_one(
            promptTokens.data() + position, std::min(256, count - position))) != 0) { return nil; }
    }

    auto sampler = std::unique_ptr<llama_sampler, decltype(runtime.llama_sampler_free)>(
        runtime.llama_sampler_chain_init(runtime.llama_sampler_chain_default_params()), runtime.llama_sampler_free);
    if (!sampler) { return nil; }
    auto *constraint = runtime.llama_sampler_init_grammar(vocabulary, grammar, "root");
    if (!constraint) { return nil; }
    runtime.llama_sampler_chain_add(sampler.get(), constraint);
    runtime.llama_sampler_chain_add(sampler.get(), runtime.llama_sampler_init_greedy());

    std::string answer;
    for (int i = 0; i < 80; ++i) {
        if (cancellation.isCancelled) { return nil; }
        llama_token token = runtime.llama_sampler_sample(sampler.get(), context.get(), -1);
        if (runtime.llama_vocab_is_eog(vocabulary, token)) { break; }
        char piece[256];
        const int length = runtime.llama_token_to_piece(vocabulary, token, piece, sizeof(piece), 0, false);
        if (length < 0 || answer.size() + length > 1024) { return nil; }
        answer.append(piece, length);
        if (!answer.empty() && answer.back() == '}') { break; }
        if (runtime.llama_decode(context.get(), runtime.llama_batch_get_one(&token, 1)) != 0) { return nil; }
    }
    return [[NSString alloc] initWithBytes:answer.data() length:answer.size() encoding:NSUTF8StringEncoding];
}
