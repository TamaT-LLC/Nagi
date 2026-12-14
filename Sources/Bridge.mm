#import "Bridge.h"
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_id_mappers.h"
#include "include/wrapper/cef_library_loader.h"
#include <map>
#include <memory>

namespace {
std::unique_ptr<CefScopedLibraryLoader> loader;
std::map<std::string, CefRefPtr<CefRequestContext>> contexts;
void (^onQuit)(void);
int livePages = 0;
bool quitting = false;

void checkForExit();
NSString* string(const CefString& value);
#include "Tools.inc"

void checkForExit() {
  if (quitting && livePages == 0 && tools.empty() && !pendingTools) {
    contexts.clear();
    CefQuitMessageLoop();
  }
}

class App final : public CefApp, public CefBrowserProcessHandler {
 public:
  explicit App(void (^ready)(void)) : ready_(ready) {}
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  CefRefPtr<CefClient> GetDefaultClient() override { return new ToolClient(); }
  void OnBeforeCommandLineProcessing(const CefString& process,
                                     CefRefPtr<CefCommandLine> args) override {
    if (!process.empty()) return;
    // 実行中の自動更新は行わない。Documents 内のバンドルから更新用の
    // ハードリンクを作ると、macOS で link(2) が終了をブロックする場合がある。
    auto disabled = args->GetSwitchValue("disable-features").ToString();
    if (!disabled.empty()) disabled += ",";
    args->AppendSwitchWithValue("disable-features", disabled + "MacAppCodeSignClone");
    // CEF 158 の Alloy タブには Chrome の BrowserWindowInterface がない。
    // FedCM の候補表示でその参照が落ちるため、ページ側にも未対応と伝える。
    auto blink = args->GetSwitchValue("disable-blink-features").ToString();
    if (!blink.empty()) blink += ",";
    args->AppendSwitchWithValue("disable-blink-features", blink + "FedCm");
  }
  void OnContextInitialized() override {
    dispatch_async(dispatch_get_main_queue(), ready_);
  }
 private:
  void (^ready_)(void);
  IMPLEMENT_REFCOUNTING(App);
};

NSString* string(const CefString& value) {
  return [NSString stringWithUTF8String:value.ToString().c_str()] ?: @"";
}

bool isWeb(const CefString& url) {
  auto value = url.ToString();
  if (!value.starts_with("https://") && !value.starts_with("http://")) return false;
  NSURLComponents* parts = [NSURLComponents componentsWithString:string(url)];
  return parts.host.length > 0 && !parts.user && !parts.password;
}
}

@interface NagiApplication : NSApplication <CefAppProtocol>
@property(nonatomic, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end
@implementation NagiApplication
- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent scope;
  [super sendEvent:event];
}
- (void)terminate:(id)sender {
  if (onQuit && !quitting) onQuit();
}
@end

BOOL StartChromium(NSString* profileRoot, void (^ready)(void), void (^quit)(void)) {
  loader = std::make_unique<CefScopedLibraryLoader>();
  if (!loader->LoadInMain()) return NO;
  [NagiApplication sharedApplication];
  if (![NSApp isKindOfClass:NagiApplication.class]) return NO;
  onQuit = quit;
  CefSettings settings;
  bool development = [NSBundle.mainBundle.bundleIdentifier hasSuffix:@".development"];
  CefString(&settings.keychain_service_name) = development ? "Nagi Dev Safe Storage" : "Nagi Desktop Safe Storage";
  CefString(&settings.keychain_account_name) = development ? "Nagi Dev" : "Nagi Desktop";
  CefString(&settings.root_cache_path) = profileRoot.UTF8String;
  CefString(&settings.locale) = "ja";
  CefString(&settings.accept_language_list) = "ja,en-US,en";
  CefString(&settings.log_file) = [profileRoot stringByAppendingPathComponent:@"cef.log"].UTF8String;
  settings.log_severity = LOGSEVERITY_ERROR;
  settings.command_line_args_disabled = true;
  std::string command = NSBundle.mainBundle.executablePath.fileSystemRepresentation;
  char *argv[] = {command.data(), nullptr};
  return CefInitialize(CefMainArgs(1, argv), settings, new App(ready), nullptr);
}

void SetBrowserWindow(NSWindow* window) { ownerWindow = window; }

BOOL OpenBrowserTool(NSString* profile, NSString* address) {
  if (quitting || toolsCompletion) return NO;
  if (!isWeb(address.UTF8String) &&
      ![@[@"chrome://extensions/", @"chrome://settings/", @"chrome://settings/clearBrowserData",
          @"chrome://downloads/", @"chrome://history/"] containsObject:address]) return NO;
  auto context = contextFor(profile);
  if (!context) return NO;
  CefWindowInfo info;
  info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  ++pendingTools;
  if (!CefBrowserHost::CreateBrowser(info, new ToolClient(true), address.UTF8String,
                                    CefBrowserSettings(), nullptr, context)) {
    --pendingTools;
    return NO;
  }
  return YES;
}

BOOL HasProfileContext(NSString* profile) {
  return contexts.contains(profile.UTF8String);
}

BOOL IsProfileOpen(NSString* profile) {
  for (auto& [_, browser] : tools) {
    if (browser->IsValid() && browser->GetHost()->GetRequestContext()->GetCachePath() == profile.UTF8String)
      return YES;
  }
  return pendingTools > 0;
}

void CloseBrowserTools(void (^done)(BOOL)) {
  toolsCompletion = [done copy];
  closeNextTool();
}

static CefRefPtr<CefBrowser> currentTool() {
  NSWindow* window = NSApp.keyWindow;
  if (!window || window == ownerWindow) return nullptr;
  auto it = tools.find(activeTool);
  if (it != tools.end() && it->second->IsValid() && windowFor(it->second) == window)
    return it->second;
  for (auto& [_, browser] : tools) {
    if (browser->IsValid() && windowFor(browser) == window) return browser;
  }
  return nullptr;
}

BOOL RunToolCommand(NSString* command) {
  auto browser = currentTool();
  if (!browser) return NO;
  auto host = browser->GetHost();
  int action = cef_id_for_command_id_name(command.UTF8String);
  if (action < 0 || !host->CanExecuteChromeCommand(action)) return NO;
  host->ExecuteChromeCommand(action, CEF_WOD_CURRENT_TAB);
  return YES;
}

BOOL EditTool(NSString* command) {
  return editFrame(currentTool(), command);
}

void RunChromium() {
  CefRunMessageLoop();
  CefShutdown();
  onQuit = nil;
  loader.reset();
}

void StopChromium() {
  quitting = true;
  auto remaining = tools;
  for (auto& [_, browser] : remaining)
    if (browser->IsValid()) browser->GetHost()->CloseBrowser(true);
  checkForExit();
}

@interface WebSurface ()
- (void)created:(CefRefPtr<CefBrowser>)browser;
- (void)closed;
@property(nonatomic, readonly) PageEvent pageEvent;
@property(nonatomic) BOOL automaticClose;
@property(nonatomic, readwrite, copy) NSData* faviconPNG;
@property(nonatomic, copy) NSArray<NSString*>* iconURLs;
@property(nonatomic, readwrite, copy) NSString* iconPage;
@property(nonatomic) NSUInteger iconGeneration;
- (void)fetchIconAt:(NSUInteger)index;
- (void)preparePopup;
- (void)abortPopup;
- (void)trackDownload:(NSUInteger)identifier callback:(CefRefPtr<CefDownloadItemCallback>)callback;
@end

namespace {
class SiteIcon final : public CefDownloadImageCallback {
 public:
  SiteIcon(WebSurface* surface, NSUInteger generation, NSUInteger index)
      : surface_(surface), generation_(generation), index_(index) {}
  void OnDownloadImageFinished(const CefString&, int status, CefRefPtr<CefImage> icon) override {
    WebSurface* surface = surface_;
    if (!surface || surface.iconGeneration != generation_) return;
    // data: 画像とキャッシュの応答は HTTP 200 にならない場合がある。
    if (status == 0 || status == 304 || (status >= 200 && status < 300)) {
      if (NSData* data = png(icon)) {
        surface.faviconPNG = data;
        surface.pageEvent(@"icon", surface.iconPage);
        return;
      }
    }
    [surface fetchIconAt:index_ + 1];
  }
 private:
  static NSData* png(CefRefPtr<CefImage> icon) {
    if (!icon || icon->IsEmpty()) return nil;
    int width = 0, height = 0;
    auto png = icon->GetAsPNG(2.0, true, width, height);
    if (!png || !png->GetSize() || png->GetSize() > 131072 ||
        width < 1 || height < 1 || width > 128 || height > 128) return nil;
    NSMutableData* data = [NSMutableData dataWithLength:png->GetSize()];
    if (png->GetData(data.mutableBytes, data.length, 0) != data.length) return nil;
    return data;
  }
  __weak WebSurface* surface_;
  NSUInteger generation_;
  NSUInteger index_;
  IMPLEMENT_REFCOUNTING(SiteIcon);
};

class Client final : public CefClient, public CefLifeSpanHandler,
                     public CefLoadHandler, public CefDisplayHandler,
                     public CefRequestHandler, public CefFocusHandler,
                     public CefFindHandler, public CefContextMenuHandler,
                     public CefDownloadHandler, public CefPermissionHandler,
                     public CefDevToolsMessageObserver, public CefJSDialogHandler {
 public:
  Client(WebSurface* surface, PageEvent event, bool popup = false)
      : surface_(surface), event_(event), pendingPopup_(popup) {}
  ~Client() override {
    if (!pendingPopup_) return;
    WebSurface* surface = surface_;
    dispatch_async(dispatch_get_main_queue(), ^{ [surface abortPopup]; });
  }
  #include "PageFeatures.inc"
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }

  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString&, bool,
                            CefRefPtr<CefJSDialogCallback> callback) override {
    // 保存確認のあるタブを時間経過だけで破棄しない。
    if (surface_.automaticClose) {
      surface_.automaticClose = NO;
      event_(@"keep", @"");
      callback->Continue(false, CefString());
      return true;
    }
    PageEvent event = event_;
    askBeforeLeaving(browser, surface_.window ?: ownerWindow, surface_.spaceName, callback, ^{ event(@"cancelClose", @""); });
    return true;
  }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    pendingPopup_ = false;
    auto host = browser->GetHost();
    host->SetAccessibilityState(STATE_ENABLED);
    observer_ = host->AddDevToolsMessageObserver(this);
    host->ExecuteDevToolsMethod(0, "Media.enable", nullptr);
    [surface_ created:browser];
  }
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    // タブの終了がウインドウ全体の performClose: に伝わらないようにする。
    NSView* view = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
    dispatch_async(dispatch_get_main_queue(), ^{ [view removeFromSuperview]; });
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    observer_ = nullptr;
    [surface_ closed];
    surface_ = nil;
    --livePages;
    checkForExit();
  }
  bool OnSetFocus(CefRefPtr<CefBrowser>, FocusSource source) override {
    return source == FOCUS_SOURCE_NAVIGATION || !surface_.window || surface_.isHiddenOrHasHiddenAncestor;
  }
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& value) override {
    event_(@"title", string(value));
  }
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& icons) override {
    auto frame = browser->GetMainFrame();
    if (!frame || !surface_ || !isWeb(frame->GetURL())) return;
    NSString* page = string(frame->GetURL());
    NSMutableArray<NSString*>* candidates = [NSMutableArray array];
    for (const auto& url : icons) {
      if (url.length() > 262144) continue;
      NSString* address = string(url);
      if (![address hasPrefix:@"data:image/"]) {
        if (!isWeb(url) || ([page hasPrefix:@"https://"] && ![address hasPrefix:@"https://"])) continue;
      }
      if (![candidates containsObject:address]) [candidates addObject:address];
      if (candidates.count == 8) break;
    }
    if (!candidates.count || [candidates isEqualToArray:surface_.iconURLs]) return;
    surface_.iconGeneration++;
    surface_.faviconPNG = nil;
    surface_.iconPage = page;
    surface_.iconURLs = candidates;
    [surface_ fetchIconAt:0];
  }
  void OnStatusMessage(CefRefPtr<CefBrowser>, const CefString& status) override {
    event_(@"link", isWeb(status) ? string(status) : @"");
  }
  void OnFullscreenModeChange(CefRefPtr<CefBrowser>, bool fullscreen) override {
    event_(@"fullscreen", fullscreen ? @"1" : @"0");
  }
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    if (frame->IsMain() && (isWeb(url) || url == "about:blank")) event_(@"url", string(url));
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool forward) override {
    event_(@"state", [NSString stringWithFormat:@"%d%d%d", loading, back, forward]);
  }
  void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) override {
    if (frame->IsMain()) {
      surface_.iconGeneration++;
      surface_.iconURLs = nil;
      surface_.iconPage = nil;
      surface_.faviconPNG = nil;
      [players_ removeAllObjects];
      event_(@"media", @"0");
      event_(@"error", @"");
    }
  }
  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code,
                   const CefString& error, const CefString& url) override {
    if (frame->IsMain() && code != ERR_ABORTED) {
      if (isWeb(url)) event_(@"url", string(url));
      event_(@"error", string(error));
    }
  }
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int,
                                  const CefString&) override {
    event_(@"error", @"ページのプロセスが終了しました。");
  }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefRequest> request, bool, bool) override {
    return frame->IsMain() && !isWeb(request->GetURL()) && request->GetURL() != "about:blank";
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString& url,
                     const CefString&, WindowOpenDisposition action, bool gesture,
                     const CefPopupFeatures&, CefWindowInfo& info, CefRefPtr<CefClient>& client,
                     CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    if (quitting || !gesture || !surface_.window || !surface_.popupHandler) return true;
    if (!url.empty() && url != "about:blank" && !isWeb(url)) return true;
    if (action != CEF_WOD_NEW_FOREGROUND_TAB && action != CEF_WOD_NEW_BACKGROUND_TAB &&
        !wantsWindow(action)) return true;
    WebSurface* child = surface_.popupHandler(url.empty() ? @"about:blank" : string(url),
                                             action == CEF_WOD_NEW_BACKGROUND_TAB, wantsWindow(action));
    if (!child) return true;
    [child preparePopup];
    info.SetAsChild((__bridge void*)child, CefRect(0, 0, child.bounds.size.width, child.bounds.size.height));
    client = new Client(child, child.pageEvent, true);
    return false;
  }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString& url,
                        WindowOpenDisposition action, bool gesture) override {
    return openLink(url, action, gesture);
  }
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> menu) override {
    if (!isWeb(params->GetLinkUrl())) return;
    menu->InsertItemAt(0, MENU_ID_USER_FIRST, "リンクを新しいタブで開く");
    menu->InsertItemAt(1, MENU_ID_USER_FIRST+1, "リンクをコピー");
  }
  bool OnContextMenuCommand(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                            CefRefPtr<CefContextMenuParams> params, int command, EventFlags) override {
    if (command == MENU_ID_USER_FIRST) return openLink(params->GetLinkUrl(), CEF_WOD_NEW_BACKGROUND_TAB, true);
    if (command != MENU_ID_USER_FIRST+1) return false;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:string(params->GetLinkUrl()) forType:NSPasteboardTypeString];
    return true;
  }
  void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect&, int active, bool final) override {
    if (final) event_(@"found", [NSString stringWithFormat:@"%d / %d", active, count]);
  }
  // Chromium のメディアイベントだけを購読し、ページのスクリプトとは通信しない。
  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method,
                       const void* data, size_t length) override {
    if (method != "Media.playerEventsAdded") return;
    NSData* json = [NSData dataWithBytesNoCopy:const_cast<void*>(data) length:length freeWhenDone:NO];
    NSDictionary* params = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    NSString* key = params[@"playerId"];
    if (!key) return;
    for (NSDictionary* item in params[@"events"]) {
      NSData* value = [item[@"value"] dataUsingEncoding:NSUTF8StringEncoding];
      if (!value) continue;
      NSDictionary* parsed = [NSJSONSerialization JSONObjectWithData:value options:0 error:nil];
      if (![parsed isKindOfClass:NSDictionary.class]) continue;
      NSString* type = parsed[@"event"];
      if ([type isEqual:@"kPlay"]) [players_ addObject:key];
      if (type && [@[@"kPause", @"kEnded", @"kWebMediaPlayerDestroyed", @"kSuspended"] containsObject:type])
        [players_ removeObject:key];
    }
    event_(@"media", players_.count ? @"1" : @"0");
  }
 private:
  static bool wantsWindow(WindowOpenDisposition action) {
    return action == CEF_WOD_NEW_WINDOW || action == CEF_WOD_NEW_POPUP;
  }
  bool openLink(const CefString& url, WindowOpenDisposition action, bool gesture) {
    if (gesture && isWeb(url)) {
      NSString* key = wantsWindow(action) ? @"window" :
                      action == CEF_WOD_NEW_BACKGROUND_TAB ? @"background" : @"open";
      event_(key, string(url));
    }
    return true;
  }
  WebSurface* surface_;
  PageEvent event_;
  bool pendingPopup_;
  NSMutableDictionary<NSNumber*, NSString*>* transfers_ = [NSMutableDictionary dictionary];
  uint64_t promptID_ = 0;
  __weak NSWindow* prompt_ = nil;
  NSMutableSet<NSString*>* players_ = [NSMutableSet set];
  CefRefPtr<CefRegistration> observer_;
  IMPLEMENT_REFCOUNTING(Client);
};
}

@implementation WebSurface {
  NSString* _profile;
  PageEvent _event;
  CefRefPtr<CefBrowser> _browser;
  BOOL _creating;
  BOOL _closing;
  NSString* _pending;
  std::map<NSUInteger, CefRefPtr<CefDownloadItemCallback>> _downloads;
}

- (instancetype)initWithProfile:(NSString*)profile event:(PageEvent)event {
  self = [super initWithFrame:NSMakeRect(0,0,900,700)];
  if (self) {
    _profile = [profile copy];
    _event = [event copy];
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  return self;
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) [self scheduleStart];
}

- (void)layout {
  [super layout];
  if (_browser && _browser->IsValid()) {
    NSView* view = (__bridge NSView*)_browser->GetHost()->GetWindowHandle();
    if (view.superview == self && !NSEqualRects(view.frame, self.bounds)) view.frame = self.bounds;
  }
  if (_pending) [self scheduleStart];
}

- (void)scheduleStart {
  if (_closing || !self.window) return;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!self.window || self->_closing || quitting) return;
    if (self->_browser && self->_browser->IsValid()) {
      self->_browser->GetHost()->SetAccessibilityState(STATE_ENABLED);
      NSAccessibilityPostNotification(self, NSAccessibilityLayoutChangedNotification);
    }
    if (!self->_pending || self->_creating || NSIsEmptyRect(self.bounds)) return;
    NSString* address = self->_pending;
    self->_pending = nil;
    [self navigate:address];
  });
}

- (void)navigate:(NSString*)address {
  if (quitting || _closing) return;
  if (_browser && _browser->IsValid()) {
    _browser->GetMainFrame()->LoadURL(address.UTF8String);
    return;
  }
  // SwiftUI の初回レイアウト前に、サイズ 0 の Chromium を作らない。
  if (_creating || !self.window || NSIsEmptyRect(self.bounds)) {
    _pending = [address copy];
    if (!_creating) [self scheduleStart];
    return;
  }
  auto context = contextFor(_profile);
  CefWindowInfo info;
  info.SetAsChild((__bridge void*)self, CefRect(0, 0, self.bounds.size.width, self.bounds.size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  _creating = YES;
  ++livePages;
  if (!context || !CefBrowserHost::CreateBrowser(info, new Client(self, _event),
        address.UTF8String, CefBrowserSettings(), nullptr, context)) {
    --livePages;
    _creating = NO;
    _event(@"error", @"ブラウザを起動できませんでした。");
  }
}

- (void)created:(CefRefPtr<CefBrowser>)browser {
  _browser = browser;
  _creating = NO;
  NSView* child = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
  child.frame = self.bounds;
  child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  if (_closing) browser->GetHost()->CloseBrowser(true);
  else if (_pending) {
    [self navigate:_pending];
    _pending = nil;
  }
}

- (void)fetchIconAt:(NSUInteger)index {
  if (_closing || !_browser || !_browser->IsValid() || index >= self.iconURLs.count) return;
  NSString* url = self.iconURLs[index];
  _browser->GetHost()->DownloadImage(url.UTF8String, true, 32, false,
                                      new SiteIcon(self, self.iconGeneration, index));
}

- (void)closed {
  self.iconGeneration++;
  _browser = nullptr;
  for (auto& [_, item] : _downloads) item->Cancel();
  _downloads.clear();
  if (!_closing) _event(@"closed", self.automaticClose ? @"auto" : @"manual");
  _closing = YES;
}
- (void)requestClose:(BOOL)automatic {
  if (_closing) return;
  self.automaticClose = automatic;
  if (_browser) _browser->GetHost()->CloseBrowser(false);
  else {
    _event(@"closed", automatic ? @"auto" : @"manual");
    [self closePage];
  }
}
- (void)closePage {
  if (_closing) return;
  _closing = YES;
  if (_browser) _browser->GetHost()->CloseBrowser(true);
}
- (PageEvent)pageEvent { return _event; }
- (void)preparePopup {
  ++livePages;
  _creating = YES;
}
- (void)abortPopup {
  if (!_creating) return;
  _creating = NO;
  --livePages;
  if (!_closing) _event(@"aborted", @"");
  checkForExit();
}
- (void)trackDownload:(NSUInteger)identifier callback:(CefRefPtr<CefDownloadItemCallback>)callback {
  if (callback) _downloads[identifier] = callback;
  else _downloads.erase(identifier);
}
- (void)cancelDownload:(NSUInteger)identifier {
  auto it = _downloads.find(identifier);
  if (it != _downloads.end()) it->second->Cancel();
}
- (BOOL)edit:(NSString*)command { return editFrame(_browser, command); }
- (void)exitFullscreen { if (_browser && _browser->GetHost()->IsFullscreen()) _browser->GetHost()->ExitFullscreen(true); }
- (void)muteAudio:(BOOL)mute { if (_browser) _browser->GetHost()->SetAudioMuted(mute); }
- (void)printPage { if (_browser) _browser->GetHost()->Print(); }
- (void)showInspector {
  if (!_browser) return;
  CefWindowInfo info;
  _browser->GetHost()->ShowDevTools(info, new ToolClient(), CefBrowserSettings(), CefPoint());
}
- (void)reloadFromOrigin { if (_browser) _browser->ReloadIgnoreCache(); }
- (void)goBack { if (_browser) _browser->GoBack(); }
- (void)goForward { if (_browser) _browser->GoForward(); }
- (void)reload { if (_browser) _browser->Reload(); }
- (void)stop { if (_browser) _browser->StopLoad(); }
- (void)focusPage { if (_browser) _browser->GetHost()->SetFocus(true); }
- (void)findText:(NSString*)text forward:(BOOL)forward next:(BOOL)next {
  if (!_browser) return;
  if (!text.length) _browser->GetHost()->StopFinding(true);
  else _browser->GetHost()->Find(text.UTF8String, forward, false, next);
}
- (void)zoom:(int)change {
  if (!_browser) return;
  auto host = _browser->GetHost();
  host->SetZoomLevel(change ? std::clamp(host->GetZoomLevel()+change, -5.0, 8.0) : 0.0);
}
@end
