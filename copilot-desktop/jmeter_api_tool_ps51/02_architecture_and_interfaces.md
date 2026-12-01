# 02 アーキテクチャとインターフェース契約

> **Copilot へ**: 関数を追加・変更するときは、この表の「契約」（引数・戻り値・副作用）を守ってください。
> 契約を変える必要があるときは、コードを書く前に「契約変更の提案」として示し、人の承認を待ってください。
> 行番号は参照実装 `jmeter_api_tool.ps1`（v1.5.0、19,621 行）での位置です。中身を確認したいときは人に「何行目から何行目を添付して」と頼んでください。

## 1. 開発時の構成（src 分割）と配布物

参照実装は 1 ファイル 19,621 行（約 2.3MB）で、Copilot の 1 回の会話には入りません。開発は機能ごとのファイルで行い、
`tools\Build-SingleFile.ps1` で番号順に連結して `dist\jmeter_api_tool.ps1`（UTF-8 BOM・CRLF）を作ります。

```
jmeter_api_tool\
├─ src\                       ← Copilot に渡す単位（1 ファイル 1,200 行以内を目安。超えたら 02 を更新して分割）
│   00_Header.ps1             コメントヘルプ・param()・StrictMode・Add-Type（ZIP）・$script:SpecJson（#@@EMBED:spec\spec.json@@）
│   01_Globals.ps1            $script:Spec の読込・$script:Ord / Inv / Warnings など共有状態の初期化
│   10_Core.Console.ps1       Write-Info / Write-Warn / New-ToolError / Has-Prop / Get-Prop
│   11_Core.Text.ps1          NormNl / Clean / XEsc / Fill / NormalizeKey / JavaHash / TextUnits / WrapLines
│   12_Core.FileCsv.ps1       Decode-TextBytes / Read-TextAuto / Get-CsvEol / Write-BytesFile / Get-TextBytes / Write-TextFile / Parse-Csv / CsvField / To-Csv
│   20_Xlsx.Reader.ps1        Load-ZipXml / Read-XlRows / Read-Xlsx / Assert-XlsxSheet
│   21_Xlsx.Writer.ps1        New-Sheet / Put-Cell / Sheet-Xml / New-Sst / Styles-Xml / Save-Book
│   22_Doc.Markdown.ps1       Md-Parse / Render-* / Build-Manual / Build-TemplateXlsx / Build-Testdata*
│   30_OpenApi.Rng.ps1        Initialize-Rng / Get-Next31 / Get-Between（-Seed で決定的）
│   31_OpenApi.Schema.ps1     Resolve-Ref / Merge-AllOf / New-Gen* （スキーマ → テストデータ）
│   32_OpenApi.Pattern.ps1    Read-P* / New-FromPattern（正規表現 → 文字列）
│   33_OpenApi.Operation.ps1  Get-Params / New-Body / Get-SuccessCodes / Get-Operations / New-OperationRequest
│   34_OpenApi.Load.ps1       Read-JsonFile / Load-OpenApi / Load-OaConfig / Apply-OaConfig / Check-TokenDir
│   40_Input.Load.ps1         Load-ApiTable / Load-SettingsTable / Read-SettingsFile / Load-Input
│   41_Input.ApiData.ps1      ヘッダデータ・入力パターン（Add-ApiData / Prepare-ApiData / Get-ApiData*）
│   42_Input.Normalize.ps1    Resolve-Settings / Parse-Url / Parse-Headers / Normalize-Api
│   50_Jmx.Builder.ps1        XEl / PStr … / JObj / JNode / Ser-* / Jmx-Text / Api-Node / Build-Jmx
│   51_Jmx.Perf.ps1           Build-PerfJmx / Get-PerfApiNode / Invoke-PerfChecks
│   52_Jmx.PerfData.ps1       データファイル・リクエストボディの項目 → 変数（Get-PerfBodyItems / Invoke-PerfDataFiles / Write-PerfFiles）
│   60_Cmd.Generate.ps1       Prepare-Data / Replace-File / Write-Jmx / Invoke-Generate / Invoke-Init / Invoke-Manual
│   61_Cmd.AddCurl.ps1        Split-CurlCommands / ConvertFrom-Curl / Set-XlsxRow / Add-CsvRow / Invoke-AddCurl
│   62_Cmd.LinuxCmd.ps1       Get-Lx* / Write-LinuxCmd / Get-Win* / Write-WindowsCmd / Write-Warmup / Invoke-LinuxCmd
│   63_Cmd.Update.ps1         Read-JxTree / Get-Upd* / Invoke-Update / Write-UpdBase
│   64_Cmd.Merge.ps1          *-Mg* / Invoke-Merge
│   65_Cmd.Run.ps1            Find-JMeterHome / Find-Java / Initialize-JMeterRuntime / Invoke-Run
│   66_Cmd.CheckData.ps1      $script:DcCSharpSource（#@@EMBED:cs\DcEngine.cs@@）/ Initialize-DataCheckEngine / Invoke-CheckData
│   98_Usage.ps1              Show-Usage
│   99_Main.ps1               コマンドの振り分け・例外 → 終了コード（ここだけが exit する）
├─ spec\spec.json             SPEC（設定 67 項目・API 列 24・テンプレート・Groovy・文言）。参照実装 67〜3083 行のヒア文字列の中身
├─ cs\DcEngine.cs             check-data の C# エンジン（C# 5）
├─ tests\*.Tests.ps1          Pester（モジュール単位）
├─ tests\golden\              参照実装で作った期待出力（JMX・txt・props 等）
├─ tools\                     Build-SingleFile / Test-Ps51Compat / Export-CopilotUpload
├─ copilot\                   このフォルダ（00〜06・skills.md・04_progress_log.md）
└─ dist\jmeter_api_tool.ps1   配布物（ビルドで作る。手で編集しない）＋ jmeter_api_tool.bat
```

### 参照実装の行範囲 → src ファイル対応表

| src | 参照実装の行（目安） | 主な関数数 |
|---|---|---|
| 00/01 | 1–66（param・初期化）、67–3083（SPEC）、3084–3096 | – |
| 10–12 | 3097–3384 | 約 30 |
| 20–21 | 3385–3948 | 約 35 |
| 22 | 3949–4571 | 約 35 |
| 30–34 | 4577–6807 | 約 150 |
| 40–42 | 6809–8115 | 約 75 |
| 50 | 8116–8485 | 約 30 |
| 51–52 | 8486–9907 | 約 60 |
| 60 | 9908–10228 | 約 15 |
| 61 | 10229–11111 | 約 25 |
| 62 | 11112–11754 | 約 30 |
| 63 | 11755–12653 | 約 50 |
| 64 | 12654–13493 | 約 50 |
| 65 | 13494–14219 | 約 20 |
| 66 | 14220–19480（うち C# が 14220–19249） | 約 10 |
| 98/99 | 19482–19621 | 2 |

## 2. 中心となるデータの形（契約）

### 2.1 `$cfg`（設定。`Resolve-Settings` の戻り値）
- `Hashtable`。キーは SPEC `settings[].key`（67 個）。値は **すべて文字列**（数値・真偽も文字列で保持し、使う側で `Parse-Bool` / `Parse-OnOff` / `[int]` 変換）。
- 未指定のキーは SPEC の `default`。未知のキーは `Write-Warn` して無視。

### 2.2 `$rec`（入力の 1 行。`Load-ApiTable` の戻り値の要素）
- `Hashtable`。キーは SPEC `api_columns[].key`（24 個）、値は文字列。`_row`（元の行番号）を持つ。

### 2.3 `$api`（正規化済み API。`Normalize-Api` の戻り値。無効行は `$null`）
主なキー: `id`（`API01` 形式）・`no`・`label`・`name`・`enabled`[bool]・`method`・`url`・`scheme`・`host`・`port`・`path`・`hostref`・
`args`（クエリ）・`headers`（`@(名前, 値)` の配列）・`body` / `bt`（ボディ形式）・`wait`・`statuses`・`texts`・`custom_error_enabled`・`custom_error_texts`・
`max_ms`・`regex` / `json`（抽出）・`pre` / `post`（Groovy）・`comment`・`perf_cat` / `perf_rate` / `perf_group` / `data_file` / `perf_cols`（perf）・
`_headers` / `_patterns`（ヘッダデータ・入力パターン）
> 正確なキー一覧は 42_Input.Normalize.ps1 の `Normalize-Api` が正本。キーを増やすときはこの節を更新する。

### 2.4 `$ctx`（生成コンテキスト。`Invoke-Generate` が作る）
`input`（入力ファイル名）・`date`・`csv_vars`・`csv_skip_header`・`plan_name`・`jmx_stem`

### 2.5 共有状態（`$script:`）
| 名前 | 初期化 | 用途 |
|---|---|---|
| `$script:Spec` | 01_Globals | SPEC（PSCustomObject） |
| `$script:Warnings` | 00_Header | `Write-Warn` の記録（List[string]） |
| `$script:Ord` / `$script:Inv` | 01_Globals | Ordinal 比較 / InvariantCulture |
| `$script:BadXml` | 11_Core.Text | XML に書けない文字の正規表現 |
| `$script:XlsxProblems` | 20_Xlsx.Reader | 読めなかったセルの記録 |
| `$script:OaConn` / `$script:OaVars` | 34_OpenApi.Load | OpenAPI 用設定 |
| `$script:IntRanges` / `$script:KnownMethods` / `$script:NoBody` | 42_Input.Normalize | 値の範囲・メソッド |
> 新しい `$script:` 変数を作るときは、この表に追記する。

## 3. 主要関数の契約（抜粋。ここに無い関数は Export-CopilotUpload の索引を参照）

| 関数 | 引数 | 戻り値 | 副作用・例外 |
|---|---|---|---|
| `Decode-TextBytes` | `[byte[]]$bytes, [string]$path` | `@(文字列, 文字コード名, Encoding, BOM長)` | 判別不能で `New-ToolError` |
| `Read-TextAuto` | `[string]$path` | `@(LF正規化済み文字列, 文字コード名)` | |
| `Write-TextFile` | `[string]$path, [string]$text, [bool]$bom = $false` | なし | UTF-8 で書く。親フォルダを作る。書けないと `New-ToolError` |
| `Parse-Csv` | `[string]$text, [string]$delim = ',', [string]$source = 'CSV', [int]$limit = 0` | 行（`string[]`）の List | 閉じていない引用符で `New-ToolError` |
| `Read-Xlsx` | `[string]$path` | `@(シート名, 行の List)` の List（シートの並び順） | Excel 不要。開けないと `New-ToolError`。読めないセルは `$script:XlsxProblems` |
| `Save-Book` | `$sheets, [string]$path, [string]$title` | なし | xlsx を ZIP として書く |
| `Load-Input` | `[string]$inputPath, [string]$settingsPath` | `@(設定の生ハッシュ, $rec の List)` | 拡張子で xlsx/csv/json を判別 |
| `Resolve-Settings` | `$raw` | `$cfg` | SPEC の既定値で補完。値の不備・矛盾は `Write-Warn`（続行できないものは `New-ToolError`） |
| `Normalize-Api` | `$rec, [int]$index, $cfg` | `$api` または `$null` | 不備は `Write-Warn` |
| `Build-Jmx` | `$cfg, $apis, $ctx` | `@(JMX文字列, ホスト割当)` | なし（純粋関数）。perf 構成なら `Build-PerfJmx` に委譲 |
| `Build-PerfJmx` | `$cfg, $apis, $ctx` | `@(JMX文字列, ホスト割当)` | なし |
| `Write-Jmx` | `[string]$path, [string]$text` | なし | BOM なし UTF-8 で `Replace-File`（既存は `.日時.bak`） |
| `Replace-File` | `[string]$path, [byte[]]$data, [string]$label` | 退避ファイルのパス or `$null` | 一時ファイル → 退避 → 置換 |
| `Write-PerfFiles` | `[string]$jmxPath, $hosts, $cfg, $apis, [string]$planName, [bool]$force` | なし | `props\` `run\` を出力 |
| `Write-LinuxCmd` | `[string]$jmxPath, [string]$outDir = '', [bool]$force = $false` | 移送ガイドの文字列 | `<名前>_linux_cmd.txt` |
| `Write-UpdBase` | `[string]$jmxPath, [string]$jmxText` | なし | `<名前>.jmx.base.json` |
| `Invoke-<Command>` | なし（スクリプトの param を読む） | 終了コード `[int]` | 利用者の誤りは `New-ToolError` |

## 4. 処理の流れ（generate）

```
Invoke-Generate
 ├ Load-Input（xlsx: Read-Xlsx / csv: Parse-Csv / json: Load-OpenApi）
 ├ Resolve-Settings → $cfg（-JmxName で output_file を上書き）
 ├ Normalize-Api × 行数 → $apis（No 重複は警告）
 ├ perf なら Invoke-PerfChecks
 ├ Prepare-Data / Get-CsvVariables / Prepare-ApiData /（perf）Invoke-PerfDataFiles
 ├ Build-Jmx（-Split なら API ごと）→ Write-Jmx →（standard）Write-UpdBase
 ├（perf）Write-PerfFiles → Write-LinuxCmd →（perf）Write-WindowsCmd → Invoke-PerfWarmupCheck
 └ 結果と次の手順を表示、警告件数を表示、return 0
```

## 5. 依存の向き（守ること）

`Core(10-12)` ← `Xlsx/Doc(20-22)` ← `OpenApi(30-34)` / `Input(40-42)` ← `Jmx(50-52)` ← `Cmd(60-66)` ← `Main(99)`
- 左のモジュールは右のモジュールの関数を呼ばない。
- `Cmd` 同士は直接呼ばない（共通処理は Core か Jmx に置く）。例外: `Invoke-Generate` → `Invoke-Update`（-UpdateJmx）。
- 新しく書く関数では、スクリプトの `param()` の変数（`$InputFile` など）を読んでよいのは `Invoke-*` 関数だけ。下位の関数には引数で渡す
  （参照実装には `Load-Input` が `$OpenApiConfig` を読むなどの例外がある。移植するときは引数化を検討し、変えた場合は契約表を更新する）。
