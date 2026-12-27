#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

// WebKit is optional on tvOS. Never bridge cookies, login forms or request
// headers.
@interface DYBrowserNavigation : NSObject
@end
@implementation DYBrowserNavigation
- (void)webView:(id)view
    decidePolicyForNavigationAction:(id)action
                    decisionHandler:(void (^)(NSInteger))decide {
  @try {
    NSURL *url = [[action valueForKey:@"request"] URL];
    NSString *host = url.host.lowercaseString;
    BOOL valid = [url.scheme isEqualToString:@"https"] && !url.user &&
                 !url.password && (!url.port || url.port.integerValue == 443) &&
                 ([host isEqualToString:@"douyin.com"] ||
                  [host hasSuffix:@".douyin.com"]);
    id target = [action valueForKey:@"targetFrame"];
    if (target && ![[target valueForKey:@"isMainFrame"] boolValue])
      valid = YES;
    decide(valid ? 1 : 0);
  } @catch (NSException *ex) {
    decide(0);
  }
}
@end

@protocol DYBrowserScript
- (instancetype)initWithSource:(NSString *)text
                 injectionTime:(NSInteger)when
              forMainFrameOnly:(BOOL)main;
- (void)addUserScript:(id)script;
@end
@protocol BrowserSurface
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)config;
- (id)loadRequest:(NSURLRequest *)request;
- (void)evaluateJavaScript:(NSString *)js
         completionHandler:(void (^)(id, NSError *))handler;
@property(nonatomic, weak) id navigationDelegate;
@property(nonatomic, readonly) NSURL *URL;
- (void)stopLoading;
@end

UIView *CreateBrowser(void) {
  @try {
    if (!NSClassFromString(@"WKWebView")) {
      if (!dlopen("/System/Library/Frameworks/WebKit.framework/WebKit",
                  RTLD_NOW | RTLD_LOCAL))
        dlopen("/System/Library/PrivateFrameworks/WebKit.framework/WebKit",
               RTLD_NOW | RTLD_LOCAL);
    }
    Class browser = NSClassFromString(@"WKWebView");
    id config = [NSClassFromString(@"WKWebViewConfiguration") new];
    if (!config || ![browser isSubclassOfClass:UIView.class] ||
        ![browser instancesRespondToSelector:@selector(initWithFrame:
                                                       configuration:)] ||
        ![browser instancesRespondToSelector:@selector(evaluateJavaScript:
                                                        completionHandler:)])
      return nil;
    if ([config respondsToSelector:NSSelectorFromString(
                                       @"setAllowsInlineMediaPlayback:")])
      [config setValue:@YES forKey:@"allowsInlineMediaPlayback"];
    if ([config respondsToSelector:
                    NSSelectorFromString(
                        @"setMediaTypesRequiringUserActionForPlayback:")])
      [config setValue:@0 forKey:@"mediaTypesRequiringUserActionForPlayback"];
    // The page supplies video URLs only. Keep audio and playback in AVPlayer.
    NSString *script =
        @"document.addEventListener('play',e=>{if(e.target instanceof "
        @"HTMLMediaElement){e.target.muted=true;if(e.target.closest('[data-e2e-"
        @"vid]'))e.target.pause()}},true)";
    id quiet = [(id<DYBrowserScript>)[NSClassFromString(@"WKUserScript") alloc]
          initWithSource:script
           injectionTime:0
        forMainFrameOnly:YES];
    if (!quiet)
      return nil;
    [(id<DYBrowserScript>)[config valueForKey:@"userContentController"]
        addUserScript:quiet];
    UIView<BrowserSurface> *view =
        (UIView<BrowserSurface> *)[(id<BrowserSurface>)[browser alloc]
            initWithFrame:UIScreen.mainScreen.bounds
            configuration:config];
    if (!view)
      return nil;
    DYBrowserNavigation *delegate = [DYBrowserNavigation new];
    objc_setAssociatedObject(view, @selector(navigationDelegate), delegate,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.navigationDelegate = delegate;
    view.userInteractionEnabled = NO;
    return view;
  } @catch (NSException *e) {
    return nil;
  }
}
void BrowserOpen(UIView *view, NSURL *url) {
  [(id<BrowserSurface>)view loadRequest:[NSURLRequest requestWithURL:url]];
}
void BrowserRun(UIView *view, NSString *js, void (^done)(id, NSError *)) {
  // A suspended or terminated web process must not hold a Swift continuation
  // forever. WKWebView callbacks and the timeout both run on the main queue.
  __block BOOL completed = NO;
  void (^finish)(id, NSError *) = ^(id value, NSError *error) {
    if (completed)
      return;
    completed = YES;
    done(value, error);
  };
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   finish(nil, nil);
                 });
  @try {
    [(id<BrowserSurface>)view evaluateJavaScript:js completionHandler:finish];
  } @catch (NSException *exception) {
    finish(nil, nil);
  }
}

void BrowserStop(UIView *view) {
  [(id<BrowserSurface>)view stopLoading];
  // SwiftUI owns removal. Keep the navigation policy in place until
  // deallocation.
}

@protocol WebsiteStore
+ (id)defaultDataStore;
+ (NSSet *)allWebsiteDataTypes;
- (void)removeDataOfTypes:(NSSet *)types
            modifiedSince:(NSDate *)date
        completionHandler:(void (^)(void))done;
@end
void BrowserClear(void (^done)(BOOL)) {
  @try {
    Class<WebsiteStore> store = NSClassFromString(@"WKWebsiteDataStore");
    if (!store) {
      done(NO);
      return;
    }
    [[store defaultDataStore] removeDataOfTypes:[store allWebsiteDataTypes]
                                  modifiedSince:NSDate.distantPast
                              completionHandler:^{
                                done(YES);
                              }];
  } @catch (NSException *error) {
    done(NO);
  }
}
