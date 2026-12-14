import Foundation

@MainActor
func checkDefaultBrowser(_ check: @escaping (Bool, String) -> Void) async {
    let app = URL(fileURLWithPath: "/Test/Nagi.app", isDirectory: true)
    let other = URL(fileURLWithPath: "/Test/Browser.app", isDirectory: true)
    let original = ["http": other, "https": other]
    var handlers = original
    var requests = [String]()
    func makeBrowser(_ apply: @escaping @MainActor (String) async throws -> Void) -> DefaultBrowser {
        DefaultBrowser(
            application: app, handler: { handlers[$0] },
            assign: { target, scheme in
                check(target == app, "起動しているアプリを指定")
                requests.append(scheme)
                try await apply(scheme)
            })
    }

    let grouped = makeBrowser { _ in handlers = ["http": app, "https": app] }
    check(grouped.currentName == "Browser" && grouped.canRequest, "起動時に現在のブラウザを取得")
    check(requests.isEmpty, "起動と読み取りだけでは変更を要求しない")
    await grouped.request()
    check(requests == ["http"], "HTTP の設定で両方が切り替われば終了")
    check(grouped.isDefault && grouped.phase == .ready && !grouped.canRequest, "設定済みでは操作を無効化")
    await grouped.request()
    check(requests == ["http"], "設定済みでは重ねて確認しない")

    handlers = original
    grouped.refresh()
    check(!grouped.isDefault && grouped.canRequest, "システム設定からの変更を反映")
    requests = []
    let separate = makeBrowser { handlers[$0] = app }
    await separate.request()
    check(requests == ["http", "https"] && separate.isDefault, "個別の設定が必要な環境")
    requests = []
    handlers["http"] = URL(fileURLWithPath: app.path, isDirectory: false)
    handlers["https"] = other
    separate.refresh()
    check(separate.currentName == "HTTP は Nagi、HTTPS は Browser", "一部の設定だけが異なる場合は両方を表示")
    await separate.request()
    check(requests == ["https"] && separate.isDefault, "末尾のスラッシュを無視して未設定のリンクだけを変更")

    handlers = original
    requests = []
    let cancelled = makeBrowser { _ in throw CocoaError(.userCancelled) }
    await cancelled.request()
    check(requests == ["http"] && cancelled.phase == .cancelled, "キャンセル直後に二度目の確認を出さない")
    check(cancelled.canRequest && cancelled.currentName == "Browser", "キャンセル後も元のブラウザ名を表示")
    requests = []
    let ignored = makeBrowser { _ in }
    await ignored.request()
    check(requests == ["http"] && ignored.phase == .unconfirmed, "完了通知だけで成功と判断しない")
    requests = []
    let partial = makeBrowser { scheme in
        if scheme == "https" { throw NSError(domain: NSOSStatusErrorDomain, code: -128) }
        handlers[scheme] = app
    }
    await partial.request()
    check(!partial.isDefault && partial.phase == .cancelled && partial.canRequest, "HTTPS の中断後も再試行可能")
    check(partial.currentName == "HTTP は Nagi、HTTPS は Browser", "中断後は実際の設定を再取得")

    requests = []
    handlers = [:]
    let missing = makeBrowser { _ in throw CocoaError(.fileWriteNoPermission) }
    check(missing.currentName == "不明" && !missing.isDefault, "開き先が見つからない場合")
    await missing.request()
    check(missing.phase == .unconfirmed && missing.canRequest && requests == ["http"], "エラー時は手動設定を案内")
    handlers = ["http": app, "https": app]
    missing.refresh()
    check(missing.phase == .ready && missing.isDefault, "外部で設定済みになれば案内を消す")

    handlers = original
    requests = []
    weak var inFlight: DefaultBrowser?
    let busy = makeBrowser { _ in
        guard let model = inFlight else { fatalError("検証対象がありません") }
        check(model.phase == .requesting && !model.canRequest, "確認中は操作不可")
        if requests.count == 1 { await model.request() }
        handlers = ["http": app, "https": app]
    }
    inFlight = busy
    await busy.request()
    check(requests == ["http"] && busy.isDefault, "二重押下でも要求は一度だけ")
}
