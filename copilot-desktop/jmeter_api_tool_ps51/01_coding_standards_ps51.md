# 01 コーディング規約（Windows PowerShell 5.1 厳守）

> **Copilot へ**: コードを出す前に、この規約の「禁止」に当たる書き方がないかを自分で確認し、回答の最後に「規約チェック: OK / 該当あり（内容）」と書いてください。

## 1. 絶対に使わない（PowerShell 7 専用・5.1 で動かない）

| 禁止 | 5.1 での書き方 |
|---|---|
| 三項演算子 `$a ? $b : $c` | `if ($a) { $x = $b } else { $x = $c }` |
| `??` `??=` | `if ($null -eq $v) { $v = '既定' }` |
| `?.` `?[]` | `if ($null -ne $o) { $o.Prop }` |
| パイプラインチェーン `&&` `\|\|` | `cmd.exe ...; if ($LASTEXITCODE -ne 0) { ... }` |
| `ForEach-Object -Parallel` / `Start-ThreadJob` | 逐次処理。どうしても必要なら Runspace プール（要相談） |
| `Join-Path a b c`（子パス 2 つ以上）/ `-AdditionalChildPath` | `Join-Path (Join-Path $a $b) $c` または `[System.IO.Path]::Combine($a, $b, $c)` |
| `ConvertFrom-Json -AsHashtable` / `-Depth` | `ConvertFrom-Json` の PSCustomObject を `Get-Prop` で読む。深いもの・大きいものは `System.Web.Script.Serialization.JavaScriptSerializer`（`MaxJsonLength` を設定） |
| `Get-Content -AsByteStream` / `Set-Content -AsByteStream` | `[System.IO.File]::ReadAllBytes()` / `WriteAllBytes()` |
| `-Encoding utf8BOM` / `utf8NoBOM` / `ansi` | `[System.IO.File]::WriteAllText($p, $s, (New-Object System.Text.UTF8Encoding($false)))` |
| `$IsWindows` `$IsLinux` `$PSStyle` | 使わない（5.1 は Windows 専用。必要なら `$PSVersionTable.PSEdition -eq 'Core'`） |
| `Test-Json` `Get-Error` `Remove-Alias` | 使わない |
| `class` の継承・`enum` 多用・`using module` | 使わない（関数とハッシュテーブルで書く。型が必要なら C#（§8）） |
| `[System.Text.Json]`・.NET Core 専用 API | .NET Framework 4.x にある API だけ |
| `.Split('ab')`（複数文字） | .NET Framework では「a か b」で分割される。`-split [regex]::Escape('ab')` か `.Split([string[]]@('ab'), [System.StringSplitOptions]::None)` |
| `.Contains('x', [StringComparison]::...)`・`.Replace(a, b, 比較)` | .NET Framework に無いオーバーロード。`.IndexOf('x', [System.StringComparison]::OrdinalIgnoreCase) -ge 0` |

## 2. ファイル・文字コード

- `.ps1` は **UTF-8（BOM 付き）・CRLF** で保存する。BOM が無いと 5.1 は CP932 として読み、日本語の文字列とコメントが化ける。
- ファイルの読み書きは **`Get-Content` / `Set-Content` / `Out-File` を使わず .NET API** で行う（5.1 と 7 で既定の文字コードが違うため）。
  - 読む: `[System.IO.File]::ReadAllBytes()` → 共通関数 `Decode-TextBytes`（BOM → UTF-8 厳格 → CP932 の順に判別）
  - 書く: `Write-TextFile $path $text $bom`（UTF-8。`$bom = $true` は Excel で開く CSV 用）。JMX は BOM なし UTF-8・LF。
- パスは `$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)` で絶対パスにしてから .NET API に渡す（.NET のカレントは PowerShell の `$PWD` と違うため、`[System.IO.Path]::GetFullPath()` は `Set-Location` 後に別の場所を指す）。
- `-LiteralPath` を使う（`[` `]` を含むファイル名対策）。`Test-Path -LiteralPath $p -PathType Leaf`。
- 改行は内部では **LF に正規化**（`NormNl`）し、書き出すときに決める。

## 3. 書き方の基本

- 先頭: `Set-StrictMode -Version 2.0` と `$ErrorActionPreference = 'Stop'`（配布ファイルの先頭で 1 回）。
- 未定義の変数・存在しないプロパティを読まない（StrictMode でエラー）。JSON 由来は `Has-Prop` / `Get-Prop` で読む。
- **比較は大文字小文字を意識**: 既定の `-eq` `-like` `-match` は大文字小文字を区別しない。区別するなら `-ceq` `-cmatch`。
  文字列メソッドは `[System.StringComparison]::Ordinal` を明示（`$script:Ord`）。数値・日付の書式は `InvariantCulture`（`$script:Inv`）。
- **配列の罠**: 要素 1 個の配列を返すと展開される。配列を返すときは `return , $list`。受け取り側は `@(...)` で包む。
  `$null` を `foreach` に渡すと 5.1 では 0 回、`@($null).Count` は 1。空判定は `$null -eq $x -or @($x).Count -eq 0`。
- `$null` は左に書く: `$null -eq $x`（配列のときの誤判定防止）。
- 出力を汚さない: 戻り値にしない呼び出しは `[void]` を付ける（`[void]$list.Add($x)`、`[void]$sb.Append()`）。関数内で不要な値をパイプラインに流さない。
- 表示は `Write-Host`（利用者向け）と共通関数 `Write-Info` / `Write-Warn`。`Write-Output` は戻り値の意味になるので使い分ける。
- スクリプトスコープの共有状態は `$script:名前` で宣言し、どこで初期化するかを 02 に書く。`$global:` は使わない。
- ハッシュテーブルの順序が出力に影響する場合は `[ordered]@{}` かキーをソート（`$keys.Sort([System.StringComparer]::Ordinal)`）。
- `+=` で配列を伸ばさない（O(n²)）。`New-Object System.Collections.Generic.List[object]` / `List[string]` / `HashSet[string]` / `Dictionary[string,object]` を使う。
- 文字列の連結はループ内では `System.Text.StringBuilder`。
- 正規表現を何度も使うなら `New-Object System.Text.RegularExpressions.Regex 'パターン'` を `$script:` に作り置く。
- `Where-Object` / `ForEach-Object` は数万件のループで遅い。大量データは `foreach ($x in $list) { }`。
- パラメータは型を付ける（`[string]$name`、`[int]$n`、`[bool]$flag`）。既定値を明示。スイッチは `[switch]`。
- 1 関数は **原則 80 行以内**、1 ソースファイルは **原則 1,200 行以内**（Copilot に丸ごと渡せる大きさ）。

## 4. 命名

- 新しく作る関数は **承認動詞-名詞**（`Get-Verb` に出る動詞。`Get` `Set` `New` `Add` `Remove` `Read` `Write` `Test` `ConvertTo` `ConvertFrom` `Invoke` `Resolve` `Initialize` `Format` `Split` `Join` `Copy` `Find` `Show` など）。
- 参照実装の既存名（`Load-Input` `Build-Jmx` `Normalize-Api` `Parse-Csv` `XEl` `PStr` など）は、**照合のためにそのまま使ってよい**（02 の索引にある名前）。新旧を混ぜて別名を作らない。
- モジュール内専用の補助関数は、モジュールの接頭辞を付ける（例: Update は `Get-Upd*`、Merge は `Get-Mg*`、Check-data は `*-Dc*`）。
- 変数: ローカルは camelCase（`$apiList`）、スクリプト共有は `$script:PascalCase`。1 文字変数はループのカウンタだけ。

## 5. コメント・ヘルプ

- すべての関数の直前に **1 行の日本語コメント**（何をして何を返すか）。戻り値が配列なら要素の意味を書く（例: `# 戻り値: @(内容, 文字コード名)`）。
- 公開コマンドの入口（`Invoke-Generate` 等）と配布ファイル先頭には、コメントベースのヘルプ（`.SYNOPSIS` `.DESCRIPTION` `.EXAMPLE`）。
- 「なぜそうしたか」（5.1 の制約・JMeter の仕様・参照実装との一致）をコメントに残す。

## 6. エラー処理

- 利用者の入力・操作の誤り: `throw (New-ToolError ('…: ' + $path))`。メッセージは **日本語で、何が悪く、どう直すか** を書く。
- 続行できる問題: `Write-Warn ('…')`。黙って無視しない。
- `try { } catch { }` で例外を握りつぶさない。捕まえるなら型を絞る（`catch [System.IO.IOException]`）か、再 `throw` する。
- 外部プロセス（`java` / `jmeter.bat`）は終了コードを必ず確認（`$LASTEXITCODE` / `Process.ExitCode`）。
- `exit` は main（`99_Main.ps1`）だけが呼ぶ。関数は `return` か `throw`。

## 7. JMX（XML）の扱い

- 生成は木ビルダー（`XEl` `PStr` `PBool` `PInt` `PLong` `PColl` `PElem` `JObj` `JNode` → `Jmx-Text`）で行う。文字列連結で XML を直接書かない。
- エスケープは `XEsc`（`& < > " '` と XML 1.0 で書けない制御文字の除去）。
- 既存 JMX を読む・更新するときは `[xml]` / `System.Xml.XmlDocument`（`PreserveWhitespace` を意識）。`jmeterTestPlan` の大文字小文字、要素と `hashTree` の対応を崩さない。
- JMeter の属性（`guiclass` `testclass` `testname` `enabled`）とプロパティ名は 5.6.3 が保存する形に合わせる。迷ったら参照実装の `output\*.jmx` を基準にする。
- Groovy（JSR223）のスクリプト本文は SPEC に置き、`Fill` の `@@キー@@` で差し込む。PowerShell 側で Groovy を組み立てない。

## 8. C#（Add-Type）を使う場合

- Windows PowerShell 5.1 の `Add-Type` は .NET Framework の C# コンパイラ（**C# 5 まで**）。
  使えない: `$"..."` 文字列補間、`?.`、`nameof`、式形式メンバー `=>`、`out var`、タプル、`using static`、パターンマッチ。
- 参照アセンブリは `-ReferencedAssemblies`（`System.Xml`、`System.IO.Compression`、`System.IO.Compression.FileSystem` 等）で明示。
- 型の二重定義を避ける: `if ($null -eq ('名前空間.型' -as [type])) { Add-Type ... }`。

## 9. 外部とのやりとり

- 生成系コマンドはネットワークに出ない。`Invoke-WebRequest` を使う場合は `-UseBasicParsing` 必須。TLS は `[Net.ServicePointManager]::SecurityProtocol` に Tls12 を追加。
- JMeter の起動は `Start-Process` ではなく `System.Diagnostics.Process`（引数の引用符・終了コード・標準出力を確実に扱う）。引数に空白・日本語を含むパスを想定する。
- ログにトークン・パスワードを出さない（参照実装は JVM 引数を `***` に置換して表示する `Format-RedactedJvmArgs` を持つ）。

## 10. テスト（Pester）

- Windows PowerShell 5.1 に同梱の **Pester 3.4.0** を前提にする（`Should Be`・`Should Throw` の旧構文。`Should -Be` は 4 以降）。
  【要確認】Pester 5 を導入できる環境なら、ここを「Pester 5 構文（`Should -Be`、`BeforeAll` 必須）」に書き換える。
- テストは `tests\<モジュール名>.Tests.ps1`。ファイル出力を伴うテストは `$TestDrive` を使う。ネットワークに出ない。
- 期待値は「参照実装の出力ファイル」か「手で確かめた小さな値」。Copilot が作った期待値をそのまま信じない。

## 11. 自己チェック（Copilot は回答の最後に書く）

```
規約チェック: [ ] PS7 専用構文なし [ ] .NET Framework にある API だけ [ ] 文字コードを .NET API で明示
              [ ] StrictMode で未定義参照なし [ ] 配列の展開対策 [ ] [void] で余計な出力なし
              [ ] エラーは New-ToolError / Write-Warn [ ] 文言・既定値は SPEC [ ] 1 関数 80 行以内 [ ] 省略（...）なし
```
