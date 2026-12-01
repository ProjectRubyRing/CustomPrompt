# 00 プロジェクトコンテキスト（jmeter_api_tool / Windows PowerShell 5.1）

> **Copilot へ**: このファイルは「何を作っているか」の正本です。ここに書かれていないことは推測せず、質問してください。
> 版: 2026-12-01 初版（参照実装: ProjectRubyRing/JMeter_API_Generate_N_C_N_v2_Grok `main` 6bebec8 / ツール v1.5.0）
> 【要確認】と書いた箇所は、案件ごとに人が書き換えてください。

## 1. ひとことで

REST API の定義（**Excel / CSV / OpenAPI(JSON) / curl コマンド**）から **Apache JMeter 5.6.3** 用の **JMX** を自動生成し、
CLI（非 GUI）で実行して JTL・HTML レポート・ログを出し、テストデータの検査やレポート用 Excel も作る、
**追加モジュール・Excel 不要**の Windows 用ツール一式。本体は **Windows PowerShell 5.1** の 1 ファイル（配布時）。

## 2. 実行環境と制約（絶対条件）

| 項目 | 内容 |
|---|---|
| OS | Windows 11 / Windows Server 2022（【要確認】実行サーバ） |
| PowerShell | **Windows PowerShell 5.1（Desktop / .NET Framework 4.x）が基準**。PowerShell 7 でも動けばよいが、5.1 で動かない書き方は不可 |
| 追加モジュール | **使わない**（ImportExcel・Pester 以外の PSGallery モジュール不可。テストの Pester は開発時のみ） |
| Excel | **インストール前提にしない**。xlsx は `System.IO.Compression` で ZIP + XML として直接読み書きする（COM 禁止） |
| JMeter / Java | JMeter 5.6.3、Java 17 以上（【要確認】）。JMX は 5.6.3 の GUI / CLI で読み込めること |
| 起動 | `jmeter_api_tool.bat` が `powershell.exe -NoProfile -ExecutionPolicy Bypass -File jmeter_api_tool.ps1 %*` で起動 |
| 文字コード | `.ps1` は **UTF-8（BOM 付き）+ CRLF**。`.bat`・`.csv` は CRLF。`.jmx`・`.md`・`.txt`・`.json`・`.properties` は LF |
| 入力の文字コード | UTF-8（BOM 有無）・UTF-16LE/BE・**Shift_JIS（CP932）** を自動判別して読む |
| ネットワーク | 生成処理（generate 等）は外部へ通信しない。通信するのは run（JMeter 実行）とウォームアップだけ |
| 機密 | アクセストークン・実ホスト名・個人情報をコード・ログ・Copilot へのプロンプトに書かない |

## 3. コマンド（サブコマンド）一覧

`jmeter_api_tool.bat <コマンド> [オプション]`（PowerShell のパラメータ名 / 別名）

| コマンド | 役割 | 主なオプション |
|---|---|---|
| `init` | 入力テンプレート（`input\api_definition.xlsx`・CSV 群）とサンプルデータを作る | `-Force` |
| `generate` | 入力 → JMX と付属ファイルを生成 | `-InputFile(-i)` `-SettingsFile(-s)` `-OutDir(-o)` `-JmxName(-n)` `-Split` `-OpenApiConfig(-c)` `-UpdateJmx(-u)` `-DryRun` `-Force(-f)` `-Seed` `-RequiredOnly` `-UseExamples` `-PlaceholderValue` `-AnyMethod` |
| `add-curl` | curl コマンドを解析して API 一覧（xlsx の空き行 / CSV 末尾）に追記 | `-Curl` `-CurlFile` `-ApiName` `-InputFile` |
| `merge` | 既存 JMX に別の JMX をスレッドグループとして追加 | `-Jmx(-t)` `-MergeJmx(-m)`（複数・ワイルドカード）`-PerApi` `-JmxName` |
| `linux-cmd` | 既存 JMX から Linux 用実行手順 `JMX名_linux_cmd.txt` を出力 | `-Jmx` |
| `run` | JMeter を CLI 実行し、結果フォルダに JTL・ログ・HTML レポート | `-Jmx` `-Threads` `-RampUp` `-Loops` `-Duration` `-Prop` `-Heap` `-JMeterHome` `-FailOnError` `-ExtraArgs` |
| `check-data` | 入力データ・ヘッダデータの全行検査、送信比率の統計検定、Excel 出力 | `-Calls` `-ResultDir(-r)` `-PropsFile(-q)` `-NoAutoProps` `-Alpha` `-MinExpected` `-MaxIssues` `-Base64` |
| `manual` | 利用方法（Markdown / xlsx）を出力 | |
| `help` / `version` | 使い方 / 版数 | |

終了コード: **0 = 成功 / 1 = 利用者の入力・操作の誤りや実行失敗**。

## 4. 入力

### 4.1 Excel（`input\api_definition.xlsx`）のシート
`API一覧` / `設定` / `ヘッダデータ` / `入力パターン` / `記入方法`

### 4.2 CSV（同じ内容を CSV で持つ場合）
`api_definition.csv`（API 一覧）・`*_settings.csv`（設定）・`*_headers.csv`（ヘッダデータ）・`*_patterns.csv`（入力パターン）

### 4.3 API 一覧の列（24 列。キー / 見出し）
`no`/No・`enabled`/有効・`name`/API名・`method`/メソッド（必須）・`url`/URL（必須）・`query`/クエリパラメータ・`headers`/ヘッダ・
`body_type`/ボディ形式（auto/json/form/raw/xml/multipart）・`body`/リクエストボディ・`wait_ms`/待機時間(ms)・`expected_status`/期待ステータス・
`expected_text`/応答検証文字列・`custom_error_enabled`/カスタムエラー有効・`custom_error_text`/カスタムエラー文字列・`max_time_ms`/応答時間上限(ms)・
`regex_extract`/正規表現抽出・`json_extract`/JSON抽出・`pre_script`/前処理スクリプト（Groovy）・`post_script`/後処理スクリプト（Groovy）・`comment`/備考・
`perf_category`/負荷区分（計測/背景）・`perf_rate`/送信量(件/時)・`perf_group`/集計グループ・`data_file`/データファイル
（最後の 4 列は perf 構成のみ。列見出しは別名（aliases）でも認識する）

### 4.4 設定（67 項目。カテゴリ: 基本・負荷・HTTP・クッキー・変数・CSVデータ・Excelデータ・前後処理・結果出力・性能試験・ウォームアップ・環境変数）
代表例: `test_plan_name` `output_file` `base_url` `threads` `ramp_up` `loops` `duration` `on_sample_error` `common_headers` `access_token_dir`
`csv_data` `csv_file` `excel_data` `result_dir` `log_response` **`jmx_structure`（standard / perf / perf_manual）** `perf_rate_per_hour`
`warmup_target_file` `jmeter_home` `java_home` `heap`。全項目の定義は SPEC（§7）の `settings` 配列が正本。

### 4.5 OpenAPI
OpenAPI 定義（JSON）＋任意の `openapi_config.csv`（PROTOCOL/HOST/PORT・ヘッダ・トークンフォルダ・`PUBLIC_BASE_URL`/`NAME_PREFIX`）。
`$ref`・`allOf`・`pattern`（正規表現から文字列を生成）・`servers`・security に対応し、**同じ `-Seed` なら同じテストデータ**を作る。

## 5. 出力（generate）

| 出力 | 内容 |
|---|---|
| `output\<名前>.jmx` | JMeter 5.6.3 の JMX（UTF-8 BOM なし・LF）。既存は `<名前>.jmx.<日時>.bak` に退避してから置換 |
| `<名前>.jmx.base.json` | `generate -UpdateJmx` の 3-way 差分用の基準（standard 構成のみ） |
| `<名前>_linux_cmd.txt` | Linux で JMeter を実行するコマンドと各プロパティの説明 |
| `warmup\` | ウォームアップ（`warmup.ps1/.bat/.sh`）と対象一覧 `<名前>_targets.txt` |
| `data\` | CSV / Excel データのひな形・サンプル |
| perf 構成のみ | `props\<名前>_p0_smoke / p1_peak / p2_longrun / p3_step / env.properties`、`run\run_<名前>.bat/.ps1/.sh` と `_helper` 群、`<名前>_windows_cmd.txt`、`data\APIxx_headers.csv` 等 |

## 6. JMX の構成（jmx_structure）

- **standard**: テストプラン直下に共通変数（UDV）・HTTP Request Defaults・共通ヘッダ・Cookie Manager、setUp / メイン / tearDown の
  スレッドグループ。メインで全 API を上から順に実行。API ごとに Header Manager・Timer・Pre/PostProcessor・抽出・アサーション。
  全パラメータは `${__P(名前,既定値)}` にして `-J名前=値` で実行時に変更可能。
- **perf**（性能・キャパシティ試験）: **API ごとのスレッドグループ**（`TG_APIxx_区分_API名[グループ]`）と定スループットタイマーで API 別の送信量を制御。
  スレッド数 = 件/s × 最大負荷倍率 × 設計応答時間 × 安全係数（リトルの法則）。負荷パターン P0（疎通）〜P3（ステップ）、
  `SEND_ONLY`（送信対象の絞り込み）・`LOAD_FACTORS` などを `-q props` / `-J` で実行時に切替。Groovy（JSR223）で監視・集計。
- **perf_manual**: perf と同じだが、定常稼働への移行を人が判断（別コンソールから `steady` / `status` / `stop`）。
- サンプラー名: `APIxx_グループ_区分_API名`（例 `API01_IN_計測_販売条件チェック`）。API の ID は No から `API01` 形式。

## 7. 設計上の重要な決まり（参照実装から）

1. **SPEC が唯一の正本**: 設定項目・API 列・テンプレート・Groovy・手順書の本文・メッセージは JSON（`$script:SpecJson` ヒア文字列）に持ち、
   コードは SPEC を読んで動く。文言や既定値をコードに直書きしない。（参照実装では RHEL 用 `jmeter_api_tool.sh` も同じ SPEC を持ち、出力が一致することをテストしている）
2. **JMX は文字列の木で組み立てる**: `XEl`（要素）・`PStr/PBool/PInt/PLong/PColl/PElem`（プロパティ）・`JObj`（テスト要素）・`JNode`（要素＋hashTree）で木を作り、
   `Jmx-Text` が 2 スペース字下げの XML 文字列にする。`[xml]` の DOM で一から作らない（出力のバイト一致のため）。
3. **決定的な出力**: 同じ入力・同じ `-Seed` なら、生成日時以外は毎回同じバイト列。ハッシュの列挙順・カルチャに依存しない
   （`[System.StringComparer]::Ordinal`、`InvariantCulture`、ソートしてから出力）。
4. **エラーの 2 種類**: 利用者の誤り = `throw (New-ToolError 'メッセージ')`（`InvalidOperationException`。main で `[ERROR] メッセージ` と終了コード 1）。
   続行できる注意 = `Write-Warn`（`$script:Warnings` に記録し最後に件数表示）。
5. **ファイル置換は安全に**: 一時ファイルに書き終えてから既存を `.日時.bak` に退避して置換（`Replace-File`）。失敗しても元が残る。
6. **大きな処理は C# に**: 全行検査エンジン（`check-data`）は C#（`Add-Type`。**C# 5 文法**）で実装し、PowerShell から呼ぶ。

## 8. 関連ツール（同じリポジトリ。今回の主対象は本体）

| ファイル | 役割 |
|---|---|
| `jmeter_csv_editor.ps1` / `.bat` | CSV Data Set が読む CSV/TSV の編集 GUI（Windows Forms + C#）。`-Check` `-AutoAdd` `-UpdateColumn` `-Analyze` |
| `jmeter_report.ps1` / `.bat` | 結果フォルダ（JTL CSV/XML・ログ）や複数 ZIP から Excel レポート。`-MergeZip` `-Guide` |
| `warmup\warmup.ps1` | JMeter 実行前の名前解決・TCP 接続・HTTP チェック |

## 9. 用語集

| 用語 | 意味 |
|---|---|
| JMX | JMeter のテスト計画ファイル（XML）。ルートは `jmeterTestPlan`、各要素の直後に子を入れる `hashTree` が続く |
| JTL | JMeter の結果ファイル（CSV / XML） |
| UDV | User Defined Variables（共通変数） |
| `__P()` | JMeter のプロパティ参照関数。`${__P(THREADS,1)}` は `-JTHREADS=10` で上書き可能 |
| 計測 / 背景 | perf 構成の負荷区分。計測 = 応答時間を評価する API、背景 = 負荷をかけるだけの API |
| 集計グループ | perf 構成で集計をまとめる単位（例 IN = イントラ、SF = Salesforce） |
| 送信量(件/時) | 負荷 100% 時の 1 時間あたり件数 |
| P0〜P3 | 負荷パターン（P0 疎通確認 10%・約 5 分 / P1 ピーク / P2 長時間 / P3 ステップ） |
| ヘッダデータ / 入力パターン | API ごとの可変ヘッダ（User-ID 等）の値ファイルと、送信比率ごとのボディ・ヘッダの組 |
| パリティ | 参照実装（または sh 版）と出力がバイト単位で一致すること |

## 10. 今回の開発の目的・範囲 【要確認：案件に合わせて書き換える】

- 目的: 参照実装と同等の機能を、**モジュールに分けたソース（`src\`）で保守できる形**で実装し、ビルドで 1 ファイルに結合して配布する。
- 範囲: 本体 `jmeter_api_tool.ps1` の全コマンド。`jmeter_csv_editor.ps1`・`jmeter_report.ps1` は第 2 段階。
- 受け入れ基準: 同梱の `input\` から generate した JMX・付属ファイルが参照実装の `output\` と（生成日時を除き）一致し、JMeter 5.6.3 で読み込めること。
