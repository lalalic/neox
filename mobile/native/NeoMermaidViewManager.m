// React Native inline Mermaid backed by the SAME bundled local renderer as
// SwiftUI Chat. No remote network access, browser navigation, or arbitrary JS.
#import <React/RCTViewManager.h>
#import <React/RCTComponent.h>
#import <WebKit/WebKit.h>
#import <math.h>

@class NeoMermaidView;
@interface NeoMermaidWeakMessageProxy : NSObject <WKScriptMessageHandler>
@property(nonatomic,weak) NeoMermaidView *owner;
@end

@interface NeoMermaidView : UIView <WKNavigationDelegate>
@property(nonatomic,copy) NSString *source;
@property(nonatomic,assign) BOOL dark;
@property(nonatomic,copy) RCTBubblingEventBlock onHeight;
- (void)receiveHeight:(id)value;
@end

@implementation NeoMermaidWeakMessageProxy
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
  [self.owner receiveHeight:message.body];
}
@end

@implementation NeoMermaidView {
  WKWebView *_webView;
  NSString *_lastIdentity;
}
- (instancetype)init {
  if ((self=[super initWithFrame:CGRectZero])) {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    NeoMermaidWeakMessageProxy *proxy = [NeoMermaidWeakMessageProxy new];
    proxy.owner=self;
    [config.userContentController addScriptMessageHandler:proxy name:@"mermaidHeight"];
    static NSString *script;
    static dispatch_once_t once;
    dispatch_once(&once,^{
      NSURL *url=[[NSBundle mainBundle] URLForResource:@"mermaid.min" withExtension:@"js"];
      if (url) script=[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL];
    });
    if (script.length) {
      [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    }
    _webView=[[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    _webView.navigationDelegate=self;
    _webView.opaque=NO;
    _webView.backgroundColor=[UIColor clearColor];
    _webView.scrollView.backgroundColor=[UIColor clearColor];
    _webView.scrollView.scrollEnabled=NO;
    _webView.translatesAutoresizingMaskIntoConstraints=NO;
    [self addSubview:_webView];
    [NSLayoutConstraint activateConstraints:@[
      [_webView.topAnchor constraintEqualToAnchor:self.topAnchor],
      [_webView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
      [_webView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
      [_webView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor]
    ]];
  }
  return self;
}
- (void)setSource:(NSString *)source {
  _source=[source copy];
  [self refresh];
}
- (void)setDark:(BOOL)dark {
  _dark=dark;
  [self refresh];
}
- (void)refresh {
  if (!_source.length || _source.length>16000) return;
  NSString *key=[NSString stringWithFormat:@"%@/%d",_source,(int)_dark];
  if ([_lastIdentity isEqualToString:key]) return;
  _lastIdentity=key;
  NSString *encoded=[[_source dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
  NSString *theme=_dark?@"dark":@"default";
  NSString *html=[NSString stringWithFormat:
    @"<!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>"
     "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; frame-src 'none'\">"
     "<style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}#chart{max-width:100%%;display:flex;align-items:center;justify-content:center;min-height:48px}#chart svg{max-width:100%%!important;width:100%%;height:auto}#error{white-space:pre-wrap;font:12px system-ui;color:#a33;padding:6px}</style></head><body>"
     "<div id='chart'></div><div id='error'></div>"
     "<script>(async function(){let measure=()=>window.webkit.messageHandlers.mermaidHeight.postMessage(Math.ceil(Math.max(80,Math.min(1200,document.getElementById('chart').scrollHeight+4))));try{"
     "if(typeof mermaid==='undefined')throw Error('Mermaid renderer unavailable');"
     "const source=new TextDecoder().decode(Uint8Array.from(atob('%@'),c=>c.charCodeAt(0)));"
     "mermaid.initialize({startOnLoad:false,securityLevel:'strict',theme:'%@',flowchart:{htmlLabels:false},maxTextSize:16000});"
     "const r=await mermaid.render('neo-mermaid-chart',source);document.getElementById('chart').innerHTML=r.svg;"
     "new ResizeObserver(measure).observe(document.getElementById('chart'));requestAnimationFrame(measure);"
     "}catch(e){document.getElementById('error').textContent='Diagram unavailable: '+String(e.message||e);measure();}})()</script></body></html>",
    encoded,theme];
  [_webView loadHTMLString:html baseURL:nil];
}
- (void)receiveHeight:(id)value {
  if (![value isKindOfClass:[NSNumber class]]) return;
  double height=[(NSNumber *)value doubleValue];
  if (!isfinite(height) || height<80 || height>1200) return;
  if (self.onHeight) self.onHeight(@{@"height":@(height)});
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
  NSString *scheme=action.request.URL.scheme ?: @"";
  decisionHandler([scheme isEqualToString:@"about"]?WKNavigationActionPolicyAllow:WKNavigationActionPolicyCancel);
}
@end

@interface NeoMermaidViewManager : RCTViewManager @end
@implementation NeoMermaidViewManager
RCT_EXPORT_MODULE(NeoMermaidView)
+ (BOOL)requiresMainQueueSetup { return YES; }
- (UIView *)view { return [NeoMermaidView new]; }
RCT_EXPORT_VIEW_PROPERTY(source,NSString)
RCT_EXPORT_VIEW_PROPERTY(dark,BOOL)
RCT_EXPORT_VIEW_PROPERTY(onHeight,RCTBubblingEventBlock)
@end
