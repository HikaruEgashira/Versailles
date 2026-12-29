# この fork について

[Grasel-Labs/Versailles](https://github.com/Grasel-Labs/Versailles)（2026-12-29 時点の main、v0.3.0 の後）を、日本語と [oMLX](https://github.com/jundot/omlx) のローカルサーバーで使うための fork。

## 本家との違い

- 送信・投稿・購入・削除などの前に確認しない。設定の「確認」タブもない（`SessionCoordinatorConfiguration.asksForConfirmation`、`SessionAssembly.swift` で切る）。
  30 秒以上待たされた依頼を「今から実行しますか？」と尋ねる質問だけは残る
- 画面と返事が日本語（macOS の第一言語が日本語のとき）。訳は `JapaneseSentences.swift` にあり、訳のない文は英語で出る
- 新規インストールは oMLX だけを使う設定で始まる（`OMLX.swift`）: `http://127.0.0.1:18372/v1` の d3-mini（判断）、ds4f（文章）、whisper-turbo（音声認識）
- 自分のサーバー（`127.0.0.1` と `*.ts.net`）には API キーがいらない
- 判断モデルと音声認識を `http://127.0.0.1` で使える（`ConfigurationStore.swift`）
- tailnet のホスト名（`*.ts.net`）を秘密の文字列と誤判定しない（同上）

## 残している拒否

確認を外しても、判定が「拒否」にした操作は実行しない。パスワードの持ち出し、`rm -rf` のような破壊的なコマンド、
指示の埋め込みが疑われるページでの危険な操作が該当する。「まだ送らないで」と言われた操作も実行しない（この判定は英語とポルトガル語だけ）。

確認がないので、モデルが送信先や対象を取り違えた場合もそのまま実行される。
