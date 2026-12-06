#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GGLocalAssistantCancellation : NSObject
- (void)cancel;
- (BOOL)isCancelled;
@end

FOUNDATION_EXPORT BOOL GGLocalAssistantIsAvailable(void);
FOUNDATION_EXPORT NSString * _Nullable GGLocalAssistantRun(NSString *modelPath, NSString *prompt, GGLocalAssistantCancellation *cancellation);

NS_ASSUME_NONNULL_END
