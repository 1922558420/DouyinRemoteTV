extern char * _Nullable RemoteTVCall(char * _Nullable json);
extern void RemoteTVRelease(char * _Nonnull result);
extern char * _Nullable RemoteTVStatus(char * _Nullable path);
#import <UIKit/UIKit.h>
UIView * _Nullable CreateBrowser(void);
void BrowserOpen(UIView * _Nonnull view, NSURL * _Nonnull url);
void BrowserSession(UIView * _Nonnull view, void (^ _Nonnull done)(NSArray<NSHTTPCookie *> * _Nonnull));
void BrowserStop(UIView * _Nonnull view);

#import <AVFoundation/AVFoundation.h>
void TVSetLeveling(BOOL enabled);
AVAudioMix * _Nullable TVLevelingMix(AVAssetTrack * _Nonnull track);
#if DEBUG && TARGET_OS_SIMULATOR
unsigned TVLevelingBuffers(void);
#endif
