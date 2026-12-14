// Chrome スタイルで表示する設定・拡張機能・開発者ツールをまとめて管理する。
// このファイルは Bridge.mm の無名名前空間で読み込む。
__weak NSWindow* ownerWindow;
std::map<int, CefRefPtr<CefBrowser>> tools;
int activeTool = 0;
int pendingTools = 0;
void (^toolsCompletion)(BOOL);

CefRefPtr<CefRequestContext> contextFor(NSString* profile) {
  auto& context = contexts[profile.UTF8String];
  if (!context) {
    CefRequestContextSettings config;
    CefString(&config.cache_path) = profile.UTF8String;
    context = CefRequestContext::CreateContext(config, nullptr);
  }
  return context;
}

NSWindow* windowFor(CefRefPtr<CefBrowser> browser) {
  NSView* view = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
  return view.window;
}

bool editFrame(CefRefPtr<CefBrowser> browser, NSString* command) {
  if (!browser || !browser->IsValid()) return false;
  auto frame = browser->GetFocusedFrame();
  if (!frame || !frame->IsValid()) return false;
  if ([command isEqualToString:@"copy:"]) frame->Copy();
  else if ([command isEqualToString:@"paste:"]) frame->Paste();
  else if ([command isEqualToString:@"cut:"]) frame->Cut();
  else if ([command isEqualToString:@"selectAll:"]) frame->SelectAll();
  else if ([command isEqualToString:@"undo:"]) frame->Undo();
  else if ([command isEqualToString:@"redo:"]) frame->Redo();
  else if ([command isEqualToString:@"pasteAsPlainText:"]) frame->PasteAndMatchStyle();
  else return false;
  return true;
}

void askBeforeLeaving(CefRefPtr<CefBrowser> browser, NSWindow* window, NSString* spaceName,
                      CefRefPtr<CefJSDialogCallback> callback, void (^cancel)(void)) {
  if (!window || window.attachedSheet) {
    cancel();
    callback->Continue(false, CefString());
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"このページを離れますか？";
  NSString* host = [NSURLComponents componentsWithString:string(browser->GetMainFrame()->GetURL())].host;
  NSString* site = spaceName.length > 0 ? [NSString stringWithFormat:@"%@  ・  %@", spaceName, host ?: @""] : host;
  alert.informativeText = [NSString stringWithFormat:@"%@\n入力した内容が保存されていない可能性があります。", site ?: @""];
  [alert addButtonWithTitle:@"ページに残る"];
  [alert addButtonWithTitle:@"離れる"];
  [window makeKeyAndOrderFront:nil];
  [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    bool leave = response == NSAlertSecondButtonReturn;
    if (!leave) cancel();
    callback->Continue(leave, CefString());
  }];
}

void finishTools(BOOL completed) {
  if (!toolsCompletion) return;
  auto block = toolsCompletion;
  toolsCompletion = nil;
  dispatch_async(dispatch_get_main_queue(), ^{ block(completed); });
}

void closeNextTool() {
  if (!toolsCompletion) return;
  if (tools.empty()) {
    if (!pendingTools) finishTools(YES);
    return;
  }
  auto browser = tools.begin()->second;
  if (browser->IsValid()) browser->GetHost()->CloseBrowser(false);
}

class ToolClient final : public CefClient, public CefLifeSpanHandler,
                         public CefJSDialogHandler, public CefFocusHandler {
 public:
  explicit ToolClient(bool pending = false) : pending_(pending) {}
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    if (pending_) {
      pending_ = false;
      --pendingTools;
    }
    int id = browser->GetIdentifier();
    tools[id] = browser;
    activeTool = id;
    if (quitting) browser->GetHost()->CloseBrowser(true);
    else if (toolsCompletion && tools.size() == 1) dispatch_async(dispatch_get_main_queue(), ^{ closeNextTool(); });
  }
  void OnGotFocus(CefRefPtr<CefBrowser> browser) override {
    activeTool = browser->GetIdentifier();
  }
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString&, bool,
                            CefRefPtr<CefJSDialogCallback> callback) override {
    if (!toolsCompletion) return false;
    askBeforeLeaving(browser, windowFor(browser) ?: ownerWindow, nil, callback, ^{ finishTools(NO); });
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    tools.erase(browser->GetIdentifier());
    dispatch_async(dispatch_get_main_queue(), ^{ closeNextTool(); checkForExit(); });
  }
 private:
  bool pending_;
  IMPLEMENT_REFCOUNTING(ToolClient);
};
