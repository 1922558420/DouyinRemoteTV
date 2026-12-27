#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

// Only the temporary, app-owned official sign-in window uses WebKit.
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

@protocol LoginDataStore
+ (instancetype)nonPersistentDataStore;
- (void)getAllCookies:(void (^)(NSArray<NSHTTPCookie *> *))completion;
@end
@protocol BrowserSurface
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)config;
- (id)loadRequest:(NSURLRequest *)request;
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
        ![browser instancesRespondToSelector:@selector(loadRequest:)])
      return nil;
    Class<LoginDataStore> storeClass = NSClassFromString(@"WKWebsiteDataStore");
    id store = [storeClass nonPersistentDataStore];
    id cookies = [store valueForKey:@"httpCookieStore"];
    if (!store || ![cookies respondsToSelector:@selector(getAllCookies:)])
      return nil;
    [config setValue:store forKey:@"websiteDataStore"];
    UIView<BrowserSurface> *view =
        (UIView<BrowserSurface> *)[(id<BrowserSurface>)[browser alloc]
            initWithFrame:UIScreen.mainScreen.bounds
            configuration:config];
    if (!view)
      return nil;
    DYBrowserNavigation *delegate = [DYBrowserNavigation new];
    objc_setAssociatedObject(view, @selector(navigationDelegate), delegate,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, @selector(getAllCookies:), cookies,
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
// No JavaScript or page-level bridge. Use the cookie store of this login
// window only. Never consult Safari or the persistent store of older builds.
void BrowserSession(UIView *view, void (^done)(NSArray<NSHTTPCookie *> *)) {
  __block BOOL completed = NO;
  void (^finish)(NSArray *) = ^(NSArray *items) {
    if (completed)
      return;
    completed = YES;
    done(items);
  };
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   finish(@[]);
                 });
  @try {
    NSURL *url = [(id<BrowserSurface>)view URL];
    if (![url.scheme isEqualToString:@"https"] ||
        ![url.host.lowercaseString isEqualToString:@"www.douyin.com"]) {
      finish(@[]);
      return;
    }
    id<LoginDataStore> cookies =
        objc_getAssociatedObject(view, @selector(getAllCookies:));
    [cookies getAllCookies:finish];
  } @catch (NSException *exception) {
    finish(@[]);
  }
}
void BrowserStop(UIView *view) { [(id<BrowserSurface>)view stopLoading]; }
