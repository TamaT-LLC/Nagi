// タブごとのダウンロードと Web サイトの権限。Client のメンバーとして使用する。
CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }

bool CanDownload(CefRefPtr<CefBrowser>, const CefString&, const CefString&) override {
  return surface_.window && !surface_.isHiddenOrHasHiddenAncestor && !quitting;
}
bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                      const CefString& suggested, CefRefPtr<CefBeforeDownloadCallback> callback) override {
  NSWindow* window = surface_.window;
  if (!window || window.attachedSheet || quitting || !item->IsValid()) return false;
  NSSavePanel* panel = [NSSavePanel savePanel];
  NSString* name = string(suggested).lastPathComponent;
  if (name.length == 0 || [name hasPrefix:@"."]) name = @"ダウンロード";
  panel.nameFieldStringValue = name;
  panel.canCreateDirectories = YES;
  panel.extensionHidden = NO;
  panel.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory
                                                           inDomains:NSUserDomainMask].firstObject;
  NSString* host = [NSURLComponents componentsWithString:string(browser->GetMainFrame()->GetURL())].host;
  panel.message = [NSString stringWithFormat:@"%@ からダウンロードします。", host ?: @"このページ"];
  auto identifier = item->GetId();
  CefRefPtr<Client> client = this;
  [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
    NSURL* target = panel.URL;
    if (result != NSModalResponseOK || !target.isFileURL || !client->surface_ || quitting || !browser->IsValid()) return;
    client->transfers_[@(identifier)] = target.path;
    client->lastTransferReport_[identifier] = CFAbsoluteTimeGetCurrent();
    client->sendProgress(identifier, 0, 0, @"running");
    callback->Continue(target.path.UTF8String, false);
  }];
  return true;
}
void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                       CefRefPtr<CefDownloadItemCallback> callback) override {
  if (!item->IsValid()) return;
  auto identifier = item->GetId();
  if (!transfers_[@(identifier)]) return;
  NSString* status = item->IsComplete() ? @"done" : item->IsCanceled() ? @"canceled" :
                     item->IsInterrupted() ? @"failed" : @"running";
  if (item->IsComplete() && !item->GetFullPath().empty())
    transfers_[@(identifier)] = string(item->GetFullPath());
  [surface_ trackDownload:identifier callback:item->IsInProgress() ? callback : nullptr];
  bool running = [status isEqual:@"running"];
  int64_t received = item->GetReceivedBytes();
  int64_t total = item->GetTotalBytes();
  if (running) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    auto it = lastTransferReport_.find(identifier);
    bool completedBytes = total > 0 && received >= total;
    if (!completedBytes && it != lastTransferReport_.end() && (now - it->second) < 0.1) {
      pendingTransfers_[identifier] = {received, total};
      if (scheduledTransfers_.insert(identifier).second) {
        double delay = std::max(0.01, 0.1 - (now - it->second));
        CefRefPtr<Client> client = this;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
          client->scheduledTransfers_.erase(identifier);
          auto pending = client->pendingTransfers_.find(identifier);
          if (pending == client->pendingTransfers_.end()) return;
          if (!client->surface_ || quitting || !client->transfers_[@(identifier)]) {
            client->pendingTransfers_.erase(pending);
            return;
          }
          PendingTransfer snapshot = pending->second;
          client->pendingTransfers_.erase(pending);
          client->lastTransferReport_[identifier] = CFAbsoluteTimeGetCurrent();
          client->sendProgress(identifier, snapshot.received, snapshot.total, @"running");
        });
      }
      return;
    }
    pendingTransfers_.erase(identifier);
    lastTransferReport_[identifier] = now;
  } else {
    pendingTransfers_.erase(identifier);
    lastTransferReport_.erase(identifier);
  }
  sendProgress(identifier, received, total, status);
  if (!running) [transfers_ removeObjectForKey:@(identifier)];
}

void sendProgress(uint32_t identifier, int64_t received, int64_t total, NSString* state) {
  NSDictionary* info = @{@"number": @(identifier), @"path": transfers_[@(identifier)],
                         @"received": @(received), @"total": @(total), @"state": state};
  NSData* data = [NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
  if (data) event_(@"transfer", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
}

bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                    const CefString& origin, uint32_t requested,
                                    CefRefPtr<CefMediaAccessCallback> callback) override {
  const auto audio = CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE;
  const auto video = CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE;
  if (!frame->IsMain() || !requested || (requested & ~(audio | video)) || !canPrompt(browser, origin)) return false;
  NSString* devices = requested == audio ? @"マイク" : requested == video ? @"カメラ" : @"カメラとマイク";
  NSAlert* alert = permissionAlert(browser, devices);
  [alert beginSheetModalForWindow:surface_.window completionHandler:^(NSModalResponse response) {
    if (response == NSAlertSecondButtonReturn && browser->IsValid()) callback->Continue(requested);
    else callback->Cancel();
  }];
  return true;
}

bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t promptID, const CefString& origin,
                            uint32_t requested, CefRefPtr<CefPermissionPromptCallback> callback) override {
  if (requested != CEF_PERMISSION_TYPE_CLIPBOARD || !canPrompt(browser, origin)) return false;
  NSAlert* alert = permissionAlert(browser, @"クリップボードの読み取り");
  alert.informativeText = @"サイト上のスクリプトがコピーした内容を読み取れるようになります。通常の ⌘V にこの許可は不要です。";
  promptID_ = promptID;
  prompt_ = alert.window;
  [alert beginSheetModalForWindow:surface_.window completionHandler:^(NSModalResponse response) {
    if (response != NSModalResponseAbort)
      callback->Continue(response == NSAlertSecondButtonReturn && browser->IsValid() ?
                         CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DISMISS);
  }];
  return true;
}

void OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t promptID, cef_permission_request_result_t) override {
  if (promptID != promptID_) return;
  if (prompt_.sheetParent) [prompt_.sheetParent endSheet:prompt_ returnCode:NSModalResponseAbort];
  prompt_ = nil;
}

bool canPrompt(CefRefPtr<CefBrowser> browser, const CefString& origin) {
  if (!surface_.window.isKeyWindow || surface_.window.attachedSheet || surface_.isHiddenOrHasHiddenAncestor)
    return false;
  NSURLComponents* main = [NSURLComponents componentsWithString:string(browser->GetMainFrame()->GetURL())];
  NSURLComponents* request = [NSURLComponents componentsWithString:string(origin)];
  return [main.scheme isEqual:@"https"] && [request.scheme isEqual:main.scheme] &&
    main.host.length > 0 && [request.host isEqual:main.host] &&
    (request.port ?: @443).intValue == (main.port ?: @443).intValue;
}

NSAlert* permissionAlert(CefRefPtr<CefBrowser> browser, NSString* kind) {
  NSURLComponents* site = [NSURLComponents componentsWithString:string(browser->GetMainFrame()->GetURL())];
  NSString* host = site.port ? [NSString stringWithFormat:@"%@:%@", site.host, site.port] : site.host;
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = [NSString stringWithFormat:@"%@ に%@を許可しますか？", host, kind];
  alert.informativeText = @"このリクエストに対してのみ許可します。";
  [alert addButtonWithTitle:@"許可しない"];
  [alert addButtonWithTitle:@"許可する"];
  return alert;
}
