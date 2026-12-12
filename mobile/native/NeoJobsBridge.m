// Only the opt-in React Native target links this bridge.
#import <Foundation/Foundation.h>
#import <React/RCTBridgeModule.h>

@interface NeoJobsBridge : NSObject <RCTBridgeModule>
@end
@implementation NeoJobsBridge
RCT_EXPORT_MODULE(NeoJobsBridge)
+ (BOOL)requiresMainQueueSetup { return NO; }
RCT_EXPORT_METHOD(dispatch:(NSString *)session action:(NSString *)action repository:(NSString *)repository jobID:(NSString *)jobID) {
    if (!session || !action || !repository || !jobID) return;
    if (session.length > 64 || action.length > 32 || repository.length > 120 || jobID.length > 64) return;
    NSDictionary *payload = @{@"session":session, @"action":action, @"repository":repository, @"jobID":jobID};
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NeoReactJobsAction" object:nil userInfo:payload];
    });
}
@end
