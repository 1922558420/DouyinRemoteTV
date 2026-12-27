extern char *RemoteTVCall(char *json);
extern void RemoteTVRelease(char *result);
extern char *RemoteTVStatus(char *path);
#import <UIKit/UIKit.h>
UIView * _Nullable CreateBrowser(void);
void BrowserOpen(UIView * _Nonnull view, NSURL * _Nonnull url);
void BrowserSession(UIView * _Nonnull view, void (^ _Nonnull done)(NSArray<NSHTTPCookie *> * _Nonnull));
void BrowserStop(UIView * _Nonnull view);
