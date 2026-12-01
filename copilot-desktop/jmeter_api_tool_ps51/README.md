# Microsoft Copilot（デスクトップアプリ）で PowerShell 5.1 の大規模ツールを AI 駆動開発するためのファイル一式

対象ツール: **jmeter_api_tool**（[ProjectRubyRing/JMeter_API_Generate_N_C_N_v2_Grok](https://github.com/ProjectRubyRing/JMeter_API_Generate_N_C_N_v2_Grok)）
REST API の定義（Excel / CSV / OpenAPI / curl）から Apache JMeter 5.6.3 の JMX を生成する、Windows PowerShell 5.1 製のツールです。
参照実装の本体 `jmeter_api_tool.ps1` は **19,621 行・約 2.3MB** あり、そのままでは Copilot の 1 回の会話に入りません。
このフォルダは「小さく分けて、毎回同じ前提を渡し、状態をファイルで引き継ぐ」ためのコンテキストファイル・スキル・プロンプト・補助スクリプトです。

---

## 1. ファイル一覧と渡し方

| ファイル | 役割 | 渡し方 |
|---|---|---|
| `00_project_context.md` | 何を作るか（目的・コマンド・入出力・JMX 構成・用語） | 毎回（Notebook なら参照に登録） |
| `01_coding_standards_ps51.md` | PowerShell 5.1 の規約（禁止構文・文字コード・エラー処理・Pester） | 毎回（同上） |
| `02_architecture_and_interfaces.md` | src 分割構成・参照実装の行範囲対応・データの形・関数の契約・依存の向き | 毎回（同上） |
| `skills.md` | 作業手順（SK-01 設計 〜 SK-13 引き継ぎ） | 毎回（同上） |
| `04_progress_log.md` | 進捗・決定事項・未解決・次にやること | **毎回、最新版を添付**（会話の最後に更新） |
| `05_checklists.md` | レビュー観点・完了の定義・統合前・リリース前 | レビュー（SK-04）のとき |
| `03_session_prompts.md` | 貼り付けて使うプロンプト（S-01〜S-12） | 渡さない（人が使う） |
| `06_notebook_instructions.txt` | Notebook の「Instructions」に貼る文面（約 800 文字） | Notebook 設定時に 1 回 |
| `tools\Export-CopilotUpload.ps1` | `.ps1` を添付できる `.ps1.txt` に変換（関数の境目で分割）／関数索引 `*.index.md` を作る | 人が実行 |
| `tools\Build-SingleFile.ps1` | `src\*.ps1` を連結して配布用 1 ファイルを作り、構文を確認 | 人が実行 |
| `tools\Test-Ps51Compat.ps1` | Copilot が書いたコードの PS7 専用構文・5.1 で挙動が変わる書き方・BOM 無しを検出 | 人が実行 |

JMX の生成ルールは、このリポジトリ直下の [`prompt`](../../prompt)（JMX ファイルの生成・編集・解析に関する追加指示）を
`jmx_rules.md` という名前でコピーして、JMX に関わる作業（SK-07）のときに添付してください（拡張子が無いファイルは添付できないため）。

---

## 2. Microsoft Copilot アプリの制約（2026-12-01 時点で確認）と、このセットでの対策

| 制約 | 内容 | 対策 |
|---|---|---|
| 添付できる形式 | PDF・DOCX・XLSX・PPTX・PNG・JPEG・**TXT・JSON・CSV・MD**。**`.ps1` は一覧に無い** | `Export-CopilotUpload.ps1` で `.ps1.txt` に変換して添付 |
| 添付の数・大きさ | **1 会話 20 ファイル**まで、1 ファイル 50MB まで | 1 会話で使うファイルを 10 前後に絞る。超えたら会話を分ける |
| 長い文書 | 50 ページ・約 5 万語を超える部分は処理されないことがある（大学の利用案内） | src を 1 ファイル 1,200 行以内に。依存先は本文でなく索引だけ渡す |
| 入力欄の文字数 | 個人アカウントで 4,000 文字程度（プラン・画面で 8,000〜16,000 の報告もある） | プロンプトは 2,000 文字以内。コードやログはファイルで添付 |
| 1 会話の往復数 | 上限がある場合がある（大学の利用案内では 50 往復） | 20 往復程度で SK-13 → 新しい会話へ |
| 記憶（メモリ） | 個人向けに「Personalization and memory」がある | **当てにしない**。前提は毎回ファイルで渡す（04 が正本） |
| Notebooks（旧 Projects） | 更新版アプリでは Projects が Notebooks に改名。Notebook ごとに **Instructions** と **参照ファイル**を持てる。Microsoft 365 Personal / Family / Premium / Pro と、職場の Copilot / Copilot Chat ライセンスで利用可。参照は Copilot Chat 利用者で 50 件まで | 使えるなら 00・01・02・skills・05 を参照に登録し、06 を Instructions に貼る |
| アカウント | 個人と職場（Entra ID）は別の環境で、データは行き来しない | **会社のコードは職場アカウントで**。トークン・実ホスト名・個人情報は貼らない |

出典:
- 添付形式・20 ファイル・50MB: Microsoft Q&A「[upload file copilot](https://learn.microsoft.com/en-us/answers/questions/5990288/upload-file-copilot)」、「[Why cant i upload pdfs, word and excel into copilot premium any more?](https://learn.microsoft.com/en-us/answers/questions/5830798/why-cant-i-upload-pdfs-word-and-excel-into-copilot)」
- 職場アカウントで添付できる形式（`.ps1` は無い）: [File formats supported by Microsoft Copilot](https://support.microsoft.com/en-us/microsoft-365-copilot/file-formats-supported-by-microsoft-365-copilot)
- 4,000 文字・50 往復・約 5 万語: [Northern Illinois University の Copilot 利用案内](https://www.niu.edu/citl/resources/toolkits/artificial-intelligence/microsoft-copilot.shtml)、文字数の変化: [Windows Latest（2024-04）](https://www.windowslatest.com/2024/04/23/copilot-on-windows-11-10-doubles-characters-limit-gets-upload-files-feature-notebook/)
- 更新版アプリ・Projects → Notebooks: [Copilot app updates](https://support.microsoft.com/en-us/microsoft-365-copilot/learning/changes-microsoft-copilot-app)、[Troubleshoot your content in the updated Copilot app](https://support.microsoft.com/en-us/microsoft-365-copilot/troubleshoot-content-copilot-app)
- Notebook の Instructions・参照: [Provide custom instructions for your Notebook](https://support.microsoft.com/en-us/microsoft-365-copilot/provide-custom-instructions-for-your-microsoft-365-copilot-notebook)、[Add references to your Notebook](https://support.microsoft.com/en-us/microsoft-365-copilot/add-references-to-your-microsoft-365-copilot-notebook)、[Notebooks が .md / .txt / .rtf に対応（2026-08）](https://techcommunity.microsoft.com/blog/microsoft-copilot-blog/copilot-notebooks-now-works-with-markdown-plain-text-and-rich-text-files/4545652)
- 記憶の設定: [Microsoft Copilot privacy controls](https://support.microsoft.com/en-us/microsoft-copilot/microsoft-copilot-privacy-controls)

> 制約はプラン・アカウント種別・段階的な配信で変わります。最初に自分の画面で「+ → 画像またはファイルを追加」の形式と、入力欄の文字数カウンタを確認してください。

---

## 3. 手順

### 3.0 準備（最初に 1 回）

1. **作業フォルダを作る**（例）
   ```powershell
   mkdir C:\work\jmeter_api_tool\src, C:\work\jmeter_api_tool\spec, C:\work\jmeter_api_tool\cs, C:\work\jmeter_api_tool\tests\golden, C:\work\jmeter_api_tool\tools, C:\work\jmeter_api_tool\copilot
   ```
   このフォルダの `*.md`・`06_notebook_instructions.txt` を `copilot\` に、`tools\*.ps1` を `tools\` にコピーします。
   `.ps1` は UTF-8（BOM 付き）のまま扱ってください（このリポジトリでは BOM 付き・CRLF で保存しています）。
2. **参照実装を取得**し、期待出力（golden）を作る
   ```powershell
   git clone https://github.com/ProjectRubyRing/JMeter_API_Generate_N_C_N_v2_Grok.git C:\work\ref
   Copy-Item C:\work\ref\output\* C:\work\jmeter_api_tool\tests\golden -Recurse
   Copy-Item C:\work\ref\input C:\work\jmeter_api_tool\input -Recurse
   ```
3. **00 と 04 の【要確認】を埋める**（実行サーバ・Java の版・今回の範囲・受け入れ基準）。
4. **関数索引を作る**（Copilot に参照実装の全体像を渡すため。約 500 関数・約 60KB）
   ```powershell
   cd C:\work\jmeter_api_tool
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Export-CopilotUpload.ps1 -Path C:\work\ref\jmeter_api_tool.ps1 -IndexOnly -OutDir .\_copilot_upload\ref -Clean
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Export-CopilotUpload.ps1 -Path C:\work\ref\jmeter_api_tool.ps1 -OutDir .\_copilot_upload\ref -MaxLines 1200
   ```
   → `jmeter_api_tool.ps1.index.md` と `jmeter_api_tool.part01.ps1.txt` 〜（関数の境目で分割、先頭に元の行範囲）ができます。
5. **Copilot アプリを準備**
   - 会社のコードを扱うなら **職場アカウント** でサインインします。
   - **Notebook が使える場合**: Notebook「jmeter_api_tool 開発」を作り、右上の「…」→ **Instructions** に `06_notebook_instructions.txt` の内容を貼って保存し、
     **Add references** で `00`・`01`・`02`・`skills.md`・`05` と `jmeter_api_tool.ps1.index.md` を登録します
     （`.md` が登録できない場合は、拡張子を `.txt` に変えて登録してください）。
   - **Notebook が使えない場合**: 毎回の会話で 00・01・02・skills・04 の 5 ファイルを添付します（20 ファイルの上限内に収まります）。

### 3.1 セッションの始め方（毎回）

1. 新しい会話（または Notebook 内の新しいチャット）を開く。
2. `04_progress_log.md`（最新）と、今日触る src の `.ps1.txt`、依存先の `*.index.md` を添付する。
3. `03_session_prompts.md` の **S-01** を貼って送る。
4. Copilot の要約（ツールの説明・注意する禁止事項・次にやること・必要なファイル）が正しいか確認する。ずれていたら訂正してから始める。

### 3.2 1 つの機能を作るループ（設計 → 実装 → テスト → レビュー → 統合）

| 段階 | 人がすること | プロンプト / スキル |
|---|---|---|
| ① 設計 | 要件を書く。契約表を確認し、OK なら 02 に反映 | S-02 / SK-01 |
| ② 実装 | 対象 src を添付。出てきた関数を src に貼り、BOM 付き UTF-8 で保存 | S-03 / SK-02 |
| ③ 5.1 確認 | `.\tools\Test-Ps51Compat.ps1 -Path .\src\xx.ps1`。Error があれば結果を貼って修正させる | S-11 / SK-06 |
| ④ テスト | テストを作らせ、**Windows PowerShell 5.1** で実行。失敗はログを添付して原因を出させる | S-04 / SK-03 → S-06 / SK-06 |
| ⑤ レビュー | **新しい会話**で、01・05・対象コードだけを渡してレビューさせる（書いた会話の思い込みを避ける） | S-05 / SK-04 |
| ⑥ 統合 | Build → 互換チェック → Pester → generate して golden と比較 → JMeter で読込 | S-08、05 の C |
| ⑦ 記録 | S-09 の出力を 04 に貼り、決定事項を 00〜02 に反映 | S-09 / SK-13 |

ポイント:
- **1 回に頼むのは 1〜3 関数・300 行まで。** 大きく頼むほど省略・取り違え・PS7 構文の混入が増えます。
- 参照実装を移植するときは、まず **S-12** で該当パートを要約させ、次に SK-02 で書かせます（いきなり書かせない）。
- Copilot の出力を貼った後は、必ず `powershell.exe`（5.1）で動かします。PowerShell 7 で動いても 5.1 で動くとは限りません。

### 3.3 巨大なコードベースでのコンテキストの節約

- **本文を渡すのは「今いじるファイル」だけ。** 呼び出す側・呼ばれる側は `Export-CopilotUpload.ps1 -IndexOnly` の索引（関数名・行・引数・説明）だけを渡します。
- SPEC（spec.json、約 3,000 行）は全体を渡さず、関係するキーの部分だけを切り出して `.json` で添付します。
- 会話が 20 往復を超えた・回答がずれてきた・添付が 15 個を超えたら、**S-09 で引き継ぎ → 04 を更新 → 新しい会話で S-01**。
- 同じ質問を繰り返さないよう、決まったことは 04 の「決定事項」に D-番号で残し、恒久的なルールは 01 / 02 に移します。

### 3.4 コンテキストファイルの更新ルール

| いつ | どのファイル | 誰が |
|---|---|---|
| 毎セッションの終わり | 04（現在の状態・決定事項・未解決・次にやること・セッション記録） | 人（S-09 の出力を貼る） |
| 関数・データの形・`$script:` 変数を追加 / 変更したとき | 02 | 人（SK-01 / S-08 の差分を確認して反映） |
| 同じ指摘・同じ誤りが 2 回出たとき | 01（禁止事項・罠に追加） | 人 |
| 作業の型が固まったとき | skills.md（新しい SK を追加） | 人 |
| 範囲・前提が変わったとき | 00 | 人 |

更新したら Notebook の参照も差し替えます（古い版が残らないよう、同じ名前で置き換え）。Git で管理すると変更履歴が追えます。

### 3.5 よくある失敗と対処

| 症状 | 原因 | 対処 |
|---|---|---|
| `予期しないトークン '?'` などの構文エラー | PS7 専用構文の混入 | `Test-Ps51Compat.ps1` を実行し、結果を貼って S-11 |
| 日本語が化ける・文字列比較が一致しない | `.ps1` を BOM なしで保存した | エディタで「UTF-8（BOM 付き）」で保存し直す。`Test-Ps51Compat` で検出可 |
| `.ps1` が添付できない | 添付できる形式に `.ps1` が無い | `Export-CopilotUpload.ps1` で `.ps1.txt` にする |
| コードが `...` で省略される・途中で切れる | 1 回の出力が大きすぎる | 頼む範囲を減らす。切れたら S-10 |
| 存在しないコマンドレットやパラメータが出る | 推測による生成 | `Get-Command 名前 -Syntax` で確認し、無ければ結果を貼って修正させる |
| 要素 1 個のときだけ落ちる | 配列の展開 | `return , $list` と `@()`（01 §3）。テストに要素 1 個のケースを入れる |
| 生成 JMX が golden と違う | ハッシュの順序・カルチャ・改行コード | SK-11。`fc.exe /n` の差分の前後を添付 |
| 以前の決定を忘れている | 会話をまたいだ記憶に頼った | 04 の決定事項を必ず添付。長い会話は分ける |

---

## 4. このセットの作り方について

- 00・02 の内容は参照実装（`main` 6bebec8、ツール v1.5.0）の README・`jmeter_api_tool.ps1` の SPEC と関数構成を読み取って作りました。行番号はこの版の目安です。
- `tools\*.ps1` は Windows PowerShell 5.1 で動く書き方で作成しています。PowerShell 7.4 で動作確認し、`Test-Ps51Compat.ps1` を参照実装 4 ファイル（`jmeter_api_tool.ps1` ほか）に実行して誤検出が 0 件であることを確認しています。Windows PowerShell 5.1 での実行は未確認です。
