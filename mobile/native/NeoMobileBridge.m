// Deliberately narrow JS -> native entry point. Each Swift screen validates
// the session, area, exact entity identity and advertised native capability.
#import <Foundation/Foundation.h>
#import <React/RCTBridgeModule.h>

// Swift implements the existing module's scoped REST method. No token or
// signed request object is ever returned to the React Native caller.
@protocol NeoMobileRESTDispatchTarget
+ (void)callWithSession:(NSString *)session method:(NSString *)method route:(NSString *)route
                   body:(NSString *)body completion:(void (^)(NSNumber *, NSString * _Nullable))completion;
@end

@interface NeoMobileBridge : NSObject <RCTBridgeModule>
@end

@implementation NeoMobileBridge
RCT_EXPORT_MODULE(NeoMobileBridge)
+ (BOOL)requiresMainQueueSetup { return NO; }

RCT_EXPORT_METHOD(dispatch:(NSString *)session
                  area:(NSString *)area
                  action:(NSString *)action
                  payload:(NSDictionary *)payload) {
  if (![session isKindOfClass:[NSString class]] || session.length > 64 ||
      ![area isKindOfClass:[NSString class]] || area.length > 32 ||
      ![action isKindOfClass:[NSString class]] || action.length > 64 ||
      ![payload isKindOfClass:[NSDictionary class]] || payload.count > 16) return;
  NSSet *allowedAreas = [NSSet setWithArray:@[@"chat", @"review", @"connector", @"practice"]];
  if (![allowedAreas containsObject:area]) return;
  NSMutableDictionary *validated = [NSMutableDictionary new];
  // Only plain JSON values; reject arbitrary ObjC objects and huge base64
  // payloads to keep the bridge a control surface, not a data exfiltration API.
  for (id key in payload) {
    if (![key isKindOfClass:[NSString class]] || [key length] > 64) return;
    id value = payload[key];
    if ([value isKindOfClass:[NSString class]]) {
      if ([value length] > 8192) return;
    } else if (![value isKindOfClass:[NSNumber class]] &&
               ![value isKindOfClass:[NSNull class]]) {
      return;
    }
    validated[key] = value;
  }
  NSDictionary *event = @{@"session":session, @"area":area, @"action":action,
                           @"payload":[validated copy]};
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NeoMobileReactAction"
                                                        object:nil userInfo:event];
  });
}
RCT_EXPORT_METHOD(rest:(NSString *)session
                  method:(NSString *)method
                  route:(NSString *)route
                  body:(NSString *)body
                  resolver:(RCTPromiseResolveBlock)resolve
                  rejecter:(RCTPromiseRejectBlock)reject) {
  if (![session isKindOfClass:NSString.class] || session.length > 64 ||
      ![method isKindOfClass:NSString.class] || method.length > 8 ||
      ![route isKindOfClass:NSString.class] || route.length > 49 ||
      ![body isKindOfClass:NSString.class] || body.length > 8192) {
    reject(@"400", @"Invalid action request", nil);
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    Class cls = NSClassFromString(@"NeoMobileRESTSession");
    if (!cls || ![cls respondsToSelector:@selector(callWithSession:method:route:body:completion:)]) {
      reject(@"501", @"Authenticated actions are unavailable", nil);
      return;
    }
    Class<NeoMobileRESTDispatchTarget> target = (Class<NeoMobileRESTDispatchTarget>)cls;
    [target callWithSession:session method:method route:route body:body completion:^(NSNumber *status, NSString *json) {
      if (json && status.integerValue >= 200 && status.integerValue < 300) resolve(json);
      else reject(status.stringValue, @"Neo action could not complete", nil);
    }];
  });
}
@end
