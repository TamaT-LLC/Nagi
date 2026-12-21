#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
typedef void (^PageEvent)(NSString *kind, NSString *value);
FOUNDATION_EXPORT BOOL StartChromium(NSString *profileRoot, void (^ready)(void), void (^quit)(void));
FOUNDATION_EXPORT void RunChromium(void);
FOUNDATION_EXPORT void StopChromium(void);
FOUNDATION_EXPORT void SetBrowserWindow(NSWindow *window);
FOUNDATION_EXPORT BOOL OpenBrowserTool(NSString *profile, NSString *address);
FOUNDATION_EXPORT void CloseBrowserTools(void (^done)(BOOL));
FOUNDATION_EXPORT BOOL EditTool(NSString *command);
FOUNDATION_EXPORT BOOL RunToolCommand(NSString *command);
FOUNDATION_EXPORT BOOL IsProfileOpen(NSString *profile);
FOUNDATION_EXPORT BOOL HasProfileContext(NSString *profile);
FOUNDATION_EXPORT BOOL IsAccessibilityActive(void);

@class WebSurface;
typedef WebSurface *_Nullable (^PopupHandler)(NSString *address, BOOL inBackground, BOOL separateWindow);

@interface WebSurface : NSView
- (instancetype)initWithProfile:(NSString *)profile event:(PageEvent)event;
@property(nonatomic, copy, nullable) PopupHandler popupHandler;
@property(nonatomic, copy) NSString *spaceName;
@property(nonatomic, readonly, nullable, copy) NSData *faviconPNG;
@property(nonatomic, readonly, nullable, copy) NSString *iconPage;
- (void)navigate:(NSString *)address;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)reloadFromOrigin;
- (void)stop;
- (void)focusPage;
- (BOOL)edit:(NSString *)command;
- (void)requestClose:(BOOL)automatic;
- (void)closePage;
- (void)findText:(NSString *)text forward:(BOOL)forward next:(BOOL)next;
- (void)zoom:(int)change;
- (void)muteAudio:(BOOL)mute;
- (void)printPage;
- (void)exitFullscreen;
- (void)showInspector;
- (void)cancelDownload:(NSUInteger)identifier;
@end
NS_ASSUME_NONNULL_END
