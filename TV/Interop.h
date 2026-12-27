extern char *RemoteTVCall(char *json);
extern void RemoteTVRelease(char *result);
extern char *RemoteTVStatus(char *path);
#import <UIKit/UIKit.h>
UIView * _Nullable CreateBrowser(void);
void BrowserOpen(UIView * _Nonnull view, NSURL * _Nonnull url);
void BrowserRun(UIView * _Nonnull view, NSString * _Nonnull js, void (^ _Nonnull done)(id _Nullable, NSError * _Nullable));
void BrowserStop(UIView * _Nonnull view);
void BrowserClear(void (^ _Nonnull done)(BOOL));
