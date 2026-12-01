# 05 チェックリスト（レビュー観点・完了の定義・統合前・リリース前）

## A. レビュー観点（SK-04 で上から順に確認）

### A-1 Windows PowerShell 5.1 互換
- [ ] 三項演算子・`??`・`?.`・`&&`・`||`・`-Parallel`・`Join-Path` の 3 引数以上がない
- [ ] PS7 専用のパラメータ（`-AsHashtable`、`-AsByteStream`、`-Encoding utf8NoBOM` など）がない
- [ ] .NET Core 専用の API・オーバーロード（`.Split('複数文字')`、`.Contains(x, 比較)`）がない
- [ ] `$IsWindows` 等の 5.1 に無い自動変数を使っていない
- [ ] `tools\Test-Ps51Compat.ps1` が Error 0 件

### A-2 正しさ
- [ ] 契約（02）どおりの引数・戻り値・例外
- [ ] 要素 1 個・0 個の配列、`$null`、空文字で正しく動く（`return , $list`、`@()`）
- [ ] 大文字小文字の比較が意図どおり（`-ceq` / `-eq`、`Ordinal`）
- [ ] 数値・日付の書式がカルチャに依存しない（`InvariantCulture`）
- [ ] ハッシュテーブルの列挙順に依存していない（出力に関わる所はソート）
- [ ] 同じ入力・同じ `-Seed` で同じ出力（決定的）

### A-3 文字コード・ファイル
- [ ] 読み込みは BOM / UTF-8 / CP932 を判別（`Decode-TextBytes`）
- [ ] 書き込みは .NET API で文字コードと BOM を明示。JMX は BOM なし UTF-8・LF
- [ ] `-LiteralPath` を使用。相対パスは絶対パスにしてから .NET に渡す
- [ ] 既存ファイルの置換は `Replace-File`（一時ファイル → 退避 → 置換）

### A-4 エラー処理・メッセージ
- [ ] 利用者の誤りは `New-ToolError`、続行可能は `Write-Warn`。握りつぶしがない
- [ ] メッセージが日本語で、原因と直し方とファイル名・行番号を含む
- [ ] 外部プロセスの終了コードを確認している

### A-5 JMX
- [ ] ビルダー（`JObj` `PStr` 等）で組み立てている。XML の手書き連結がない
- [ ] 要素と `hashTree` の対応、`guiclass` / `testclass` / プロパティ名・型が 5.6.3 の保存形式どおり
- [ ] 実行時に変える値は `${__P(名前,既定値)}`（`PFun`）
- [ ] プラグインが必要な要素を使っていない（使う場合は明記）

### A-6 保守性・性能
- [ ] 文言・既定値・Groovy は SPEC にある（コードに直書きしていない）
- [ ] 1 関数 80 行以内、関数の直前に 1 行コメント
- [ ] 大量データで `+=`・`Where-Object` を多用していない（`List[T]`・`StringBuilder`・`foreach`）
- [ ] `[void]` で不要な出力を抑えている
- [ ] 依存の向き（02 §5）を守っている

### A-7 セキュリティ
- [ ] トークン・パスワード・実ホスト名をログ・コード・テストデータに書いていない
- [ ] 外部への通信がない（run / warmup 以外）

## B. 完了の定義（1 関数・1 機能ごと）

- [ ] SK-01 の契約表どおりに実装され、02 に反映済み
- [ ] Pester テストあり（正常・境界・異常）、すべて成功
- [ ] Windows PowerShell 5.1（`powershell.exe`）で実行して成功（PowerShell 7 だけで確認していない）
- [ ] `Test-Ps51Compat` Error 0 件、Warn は確認済み
- [ ] SK-04 のレビューで「致命」「重要」が 0 件
- [ ] 04_progress_log 更新済み

## C. 統合前（ビルドするたび）

```powershell
.\tools\Build-SingleFile.ps1                                   # dist\jmeter_api_tool.ps1 を作り構文確認
.\tools\Test-Ps51Compat.ps1 -Path .\src, .\dist\jmeter_api_tool.ps1
powershell.exe -NoProfile -Command "Invoke-Pester .\tests"
.\dist\jmeter_api_tool.bat generate -i input\api_definition.csv -o work\std
.\dist\jmeter_api_tool.bat generate -i input\stb4\api_definition_stb4.csv -o work\stb4
fc.exe /n work\std\api_test.jmx tests\golden\api_test.jmx       # 生成日時の行以外に差がないこと
```
- [ ] 上がすべて成功
- [ ] 生成した JMX を JMeter 5.6.3 の GUI で開いてエラーがない
- [ ] `jmeter -n -t <JMX> -l work\r.jtl` で読み込みエラーがない（負荷をかけない設定・ローカルの接続先で）

## D. リリース前

- [ ] `dist\jmeter_api_tool.ps1` が UTF-8 BOM・CRLF、`.bat` が CRLF
- [ ] `version` の表示・SPEC の `tool.version`・README の版数が一致
- [ ] `help` の内容が最新
- [ ] クリーンな Windows 11（追加モジュールなし・Excel なし）で init → generate → run が成功
