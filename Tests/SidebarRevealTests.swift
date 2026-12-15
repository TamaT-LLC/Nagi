import CoreGraphics
import Foundation

func checkSidebarReveal(_ check: (Bool, String) -> Void) {
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    var reveal = SidebarReveal(docked: true)
    reveal.pointerMoved(to: CGPoint(x: 0, y: 400), in: bounds, buttonsPressed: false)
    check(!reveal.peeking && reveal.pendingTimer == .none, "固定表示中は左端ホバーを無視する")

    // 非表示へ切り替え（ポインタが左端外）→ 左端ホバーで表示予約 → タイマー発火で表示
    reveal.setDocked(false, pointer: CGPoint(x: 88, y: 775), in: bounds)
    check(!reveal.suppressedEdge && !reveal.peeking, "トグルボタン位置から隠した直後はエッジ抑制しない")
    reveal.pointerMoved(to: CGPoint(x: 0, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .show && !reveal.peeking, "左端到達で表示タイマーを予約する")
    reveal.pointerMoved(to: CGPoint(x: 120, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .none && !reveal.peeking, "素通りした場合は表示予約を取り消す")

    // 境界値（x == edgeTriggerWidth, y == maxY）でも反応する
    reveal.pointerMoved(
        to: CGPoint(x: SidebarReveal.edgeTriggerWidth, y: bounds.maxY), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .show, "エッジ境界ピクセルで表示予約する")
    reveal.fireTimer()
    check(reveal.peeking && reveal.pendingTimer == .none, "表示タイマー発火でフローティング表示になる")

    // フローティング表示中にサイドバー外へ移動 → 非表示予約 → 戻るとキャンセル → 再度外へ出て閉じる
    reveal.pointerMoved(to: CGPoint(x: SidebarReveal.sidebarWidth + 1, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.peeking && reveal.pendingTimer == .hide, "サイドバー外へ出ると非表示タイマーを予約する")
    reveal.pointerMoved(to: CGPoint(x: SidebarReveal.sidebarWidth, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.peeking && reveal.pendingTimer == .none, "猶予内にサイドバーへ戻ると非表示予約を取り消す")
    reveal.pointerMoved(to: CGPoint(x: 400, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    check(!reveal.peeking && reveal.pendingTimer == .none, "非表示タイマー発火で閉じる")

    // Web ページ内でドラッグしながら左端へ到達しても開かない
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: true)
    check(reveal.pendingTimer == .none && !reveal.peeking, "ページ内のドラッグ操作では左端ホバーを発火しない")

    // 左端上でのクリックは表示予約をキャンセルする
    reveal.pointerMoved(to: CGPoint(x: 3, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .show, "クリック前の表示予約")
    reveal.pointerDown(at: CGPoint(x: 3, y: 400), in: bounds, isPrimary: true)
    check(reveal.pendingTimer == .none && !reveal.peeking, "左端クリックで表示予約を取り消す")

    // 左端にポインタがある状態で ⌘S により隠した場合は、一度外へ出るまで再表示しない
    reveal.setDocked(true)
    reveal.setDocked(false, pointer: CGPoint(x: 4, y: 400), in: bounds)
    check(reveal.suppressedEdge, "左端上で隠した場合はエッジ抑制を有効にする")
    reveal.pointerMoved(to: CGPoint(x: 5, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .none && !reveal.peeking, "エッジ抑制中は再表示しない")
    reveal.pointerMoved(to: CGPoint(x: 50, y: 400), in: bounds, buttonsPressed: false)
    check(!reveal.suppressedEdge, "トリガー領域から離れるとエッジ抑制を解除する")
    reveal.pointerMoved(to: CGPoint(x: 5, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    check(reveal.peeking, "解除後は左端ホバーで再表示できる")

    // サイドバー外をクリックしたら即座に閉じる
    reveal.pointerDown(at: CGPoint(x: 420, y: 400), in: bounds, isPrimary: true)
    check(!reveal.peeking && reveal.pendingTimer == .none, "ページ側クリックで即座に閉じる")

    // サイドバー内から外へのドラッグ（ピンを別ウインドウへ出す操作）中は閉じない
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.pointerDown(at: CGPoint(x: 80, y: 500), in: bounds, isPrimary: true)
    check(reveal.draggingInSidebar, "サイドバー内の左クリックでドラッグ保護を開始する")
    reveal.pointerMoved(to: CGPoint(x: 450, y: 500), in: bounds, buttonsPressed: true)
    check(reveal.peeking && reveal.pendingTimer == .none, "サイドバーからのドラッグ中は外に出ても閉じない")
    reveal.pointerExitedWindow(buttonsPressed: true)
    check(reveal.peeking && reveal.pendingTimer == .none, "ドラッグ中はウインドウ外でも閉じない")
    reveal.pointerUp(at: CGPoint(x: 450, y: 500), in: bounds)
    check(!reveal.draggingInSidebar && reveal.pendingTimer == .hide, "ドロップ後に外にいれば非表示タイマーを予約する")
    reveal.fireTimer()
    check(!reveal.peeking, "ドロップ後の非表示タイマーで閉じる")

    // performDrag 等で mouseUp が届かなかった場合も、次のボタン非押下ムーブやウインドウ外退出でドラッグ保護を解除する
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.pointerDown(at: CGPoint(x: 50, y: 780), in: bounds, isPrimary: true)
    reveal.pointerMoved(to: CGPoint(x: 400, y: 780), in: bounds, buttonsPressed: false)
    check(!reveal.draggingInSidebar && reveal.pendingTimer == .hide, "ボタン非押下ムーブでドラッグ保護の取り残しを防ぐ")
    reveal.pointerMoved(to: CGPoint(x: 50, y: 780), in: bounds, buttonsPressed: false)
    reveal.pointerDown(at: CGPoint(x: 50, y: 780), in: bounds, isPrimary: true)
    reveal.pointerExitedWindow(buttonsPressed: false)
    check(!reveal.draggingInSidebar && reveal.pendingTimer == .hide, "ボタンを放してウインドウ外へ出た時は残留ドラッグを解除して閉じる")

    // 右クリック・中クリックで外へドラッグ・解放した場合は非表示予約する（左ドラッグ保護は維持）
    reveal.pointerMoved(to: CGPoint(x: 100, y: 400), in: bounds, buttonsPressed: false)
    reveal.pointerDown(at: CGPoint(x: 100, y: 400), in: bounds, isPrimary: false)
    check(!reveal.draggingInSidebar, "右クリック・中クリックではドラッグ保護を立てない")
    reveal.pointerMoved(to: CGPoint(x: 340, y: 400), in: bounds, buttonsPressed: true)
    check(reveal.pendingTimer == .hide, "非主ボタンのドラッグでサイドバー外に出たら非表示予約する")
    reveal.pointerMoved(to: CGPoint(x: 100, y: 400), in: bounds, buttonsPressed: true)
    check(reveal.pendingTimer == .none, "サイドバー内に戻すと非表示予約を取り消す")
    reveal.pointerUp(at: CGPoint(x: 340, y: 400), in: bounds, isPrimary: false, buttonsPressed: false)
    check(reveal.pendingTimer == .hide, "非主ボタンをサイドバー外で放した場合も非表示予約する")
    reveal.pointerMoved(to: CGPoint(x: 100, y: 400), in: bounds, buttonsPressed: false)
    reveal.pointerDown(at: CGPoint(x: 100, y: 400), in: bounds, isPrimary: true)
    reveal.pointerUp(at: CGPoint(x: 340, y: 400), in: bounds, isPrimary: false, buttonsPressed: true)
    check(reveal.draggingInSidebar && reveal.pendingTimer == .none, "左ドラッグ中に非主ボタンを放しても左ドラッグ保護を維持する")
    reveal.pointerUp(at: CGPoint(x: 100, y: 400), in: bounds, isPrimary: true, buttonsPressed: false)
    reveal.setMenuTracking(true)
    reveal.pointerMoved(to: CGPoint(x: 340, y: 400), in: bounds, buttonsPressed: false)
    reveal.setWindowActive(false)
    check(reveal.peeking && reveal.pendingTimer == .none, "コンテキストメニュー展開中は表示を維持する")
    reveal.setWindowActive(true)
    reveal.setMenuTracking(false, pointer: CGPoint(x: 340, y: 400), in: bounds)
    check(reveal.pendingTimer == .hide, "メニュー終了時にカーソルが外なら非表示予約する")
    reveal.fireTimer()
    check(!reveal.peeking, "メニュー終了後に閉じる")

    // ウインドウ外退出とウインドウ非アクティブ化
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.pointerExitedWindow()
    check(reveal.pendingTimer == .none && !reveal.peeking, "表示予約中にウインドウ外へ出たら予約を取り消す")
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.pointerExitedWindow()
    check(reveal.peeking && reveal.pendingTimer == .hide, "表示中にウインドウ外へ出たら非表示予約する")
    reveal.setWindowActive(false)
    check(!reveal.peeking && reveal.pendingTimer == .none, "ウインドウ非アクティブ時は即座に閉じる")
    reveal.setWindowActive(true)

    // ブロック中（全画面動画・シート表示・リサイズ中）は閉じて発火させない
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.setBlocked(true)
    check(!reveal.peeking && reveal.pendingTimer == .none, "シートや全画面動画に入ると即座に閉じる")
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .none && !reveal.peeking, "ブロック中は左端ホバーを発火しない")
    reveal.setBlocked(false)

    // Esc や新規タブによる明示解除（左端上ならエッジ抑制）
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.dismissPeek(pointer: CGPoint(x: 2, y: 400), in: bounds)
    check(!reveal.peeking && reveal.suppressedEdge, "左端上での解除はエッジ抑制を立てる")
    reveal.clearEdgeSuppression()
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    check(!reveal.suppressedEdge && reveal.pendingTimer == .show, "退出後に左端へ戻っていた場合もエッジ抑制を解除して再表示できる")
    reveal.fireTimer()
    reveal.dismissPeek(pointer: CGPoint(x: 2, y: 400), in: bounds)
    reveal.pointerExitedWindow()
    check(!reveal.suppressedEdge, "ウインドウ外へ出るとエッジ抑制が解除される")

    // 非アクティブ・再アクティブ時のエッジ抑制判定（ポインタが左端外・ウインドウ外なら解除、左端上なら維持）
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.dismissPeek(pointer: CGPoint(x: 2, y: 400), in: bounds)
    reveal.setWindowActive(false, pointer: CGPoint(x: 2, y: 400), in: bounds)
    check(reveal.suppressedEdge, "左端上のまま非アクティブになっても抑制を維持する")
    reveal.setWindowActive(true, pointer: CGPoint(x: 2, y: 400), in: bounds)
    check(reveal.suppressedEdge, "左端上のまま復帰しただけでは抑制を維持する")
    reveal.setWindowActive(false, pointer: CGPoint(x: 2, y: 400), in: bounds)
    reveal.setWindowActive(true, pointer: CGPoint(x: -20, y: 400), in: bounds)
    check(!reveal.suppressedEdge, "復帰時にポインタがウインドウ外なら抑制を解除する")
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    check(reveal.pendingTimer == .show, "抑制解除後の最初の左端ホバーで表示予約する")
    reveal.fireTimer()
    reveal.dismissPeek(pointer: CGPoint(x: 2, y: 400), in: bounds)
    reveal.setWindowActive(false, pointer: CGPoint(x: 200, y: 400), in: bounds)
    check(!reveal.suppressedEdge, "非アクティブ化時にポインタが左端外なら抑制を解除する")
    reveal.setWindowActive(true, pointer: CGPoint(x: 200, y: 400), in: bounds)

    // ピーク中から固定表示へ切り替え
    reveal.pointerMoved(to: CGPoint(x: 2, y: 400), in: bounds, buttonsPressed: false)
    reveal.fireTimer()
    reveal.setDocked(true)
    check(reveal.docked && !reveal.peeking && reveal.pendingTimer == .none, "固定表示への切り替えでピーク状態を解除する")

    // 空の bounds では反応しない
    reveal.setDocked(false)
    reveal.pointerMoved(to: .zero, in: .zero, buttonsPressed: false)
    check(reveal.pendingTimer == .none && !reveal.peeking, "空の矩形では反応しない")

    // 新規タブ「＋」ボタンはピン留め解除のドロップ先から除外し、見出しと下の余白は許可する
    let frames = [
        SidebarFrame(item: .rail, rect: CGRect(x: 0, y: 0, width: 268, height: 700)),
        SidebarFrame(item: .feed, rect: CGRect(x: 0, y: 200, width: 268, height: 420)),
        SidebarFrame(item: .tabHeading, rect: CGRect(x: 10, y: 210, width: 220, height: 29)),
        SidebarFrame(item: .newTabButton, rect: CGRect(x: 233, y: 213, width: 23, height: 23)),
    ]
    check(SidebarFrame.hit(CGPoint(x: 244, y: 224), in: frames) == nil, "新規タブの＋ボタンへのドロップはピン留め解除にしない")
    check(SidebarFrame.hit(CGPoint(x: 60, y: 224), in: frames)?.item == .tabHeading, "タブ見出しへのドロップはピン留め解除を許可する")
    check(SidebarFrame.hit(CGPoint(x: 100, y: 360), in: frames)?.item == .tabHeading, "タブ一覧の下の余白へのドロップは引き続き許可する")
}
