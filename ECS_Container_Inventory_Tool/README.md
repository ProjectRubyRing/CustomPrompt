# ECS コンテナ構成一覧ツール (Windows PowerShell 5.1)

docker compose のビルド一式 (UBI 9.8 + Red Hat build of OpenJDK 21 + JBoss EAP 8.1.9 などを想定) のトップディレクトリを選ぶと、
**ECS のタスクで動くコンテナに何がセットアップされ、使える状態か** を洗い出し、Excel (モノトーン) の一覧にします。
各行に **セキュリティ診断の要否 (必要 / 要確認 / 不要 / 参考) と理由** を出力します。

> **重要: これはビルド一式 (compose・Dockerfile・ECS タスク定義・コピーされるファイル) の静的解析です。**
> 実行中のコンテナの中を調べた結果ではありません。ベースイメージの中身や `RUN` の実行結果は推定です。
> 実機と照合したい場合は、後述の `tools/collect-container-facts.sh` をコンテナ内で実行し、その結果を `-Evidence` で渡してください。

## 動作環境

- Windows 11 / Windows PowerShell 5.1 (PowerShell 7 でも動作)
- Excel 出力には Microsoft Excel (COM) が必要。Excel が無い場合は CSV (UTF-8 BOM 付き) を代わりに出力します。
- 外部モジュールは不要。ネットワークにも接続しません (Docker も不要)。

## 使い方

1. `Run-ContainerInventory.bat` をダブルクリックし、ビルド一式のトップディレクトリ (compose.yaml があるフォルダ) を選ぶ。
2. `output\ContainerInventory_<フォルダ名>_<日時>.xlsx` が作られる。

コマンドラインから:

```bat
Run-ContainerInventory.bat -Path C:\work\my-ecs-build
Run-ContainerInventory.bat -Path C:\work\my-ecs-build -Csv -Open
powershell -NoProfile -STA -ExecutionPolicy Bypass -File scripts\Invoke-ContainerInventory.ps1 -Path C:\work\my-ecs-build -OutputDir D:\reports
```

| パラメーター | 内容 |
|---|---|
| `-Path` | ビルド一式のトップディレクトリ。省略時はフォルダ選択ダイアログ |
| `-OutputDir` | 出力先 (既定: ツールの `output` フォルダ)。ファイル名は日時付き、絶対パスで保存 |
| `-ComposeFile` | 読む compose ファイルを指定 (既定は docker compose と同じく `compose.yaml` 等 + `compose.override.yaml`) |
| `-ConfigPath` | 判定ルール (既定: `config\InventoryRules.psd1`) |
| `-Evidence` | 実機で `collect-container-facts.sh` / `check_*.sh` を実行した出力 (複数可) |
| `-Baseline` | 同じスクリプトを素のベースイメージで実行した出力 (依存関係で増えた RPM の判定用) |
| `-Csv` | Excel に加えて CSV も出力 |
| `-NoExcel` | Excel を使わず CSV だけ出力 |
| `-NoCheckScript` | 実機確認用スクリプト (`check_<サービス>_*.sh`) を出力しない |
| `-Open` | 出力後に Excel で開く |

終了コード: 0 = 正常 / 1 = フォルダ未選択 / 2 = 解析エラー / 4 = Excel 出力失敗 (CSV を代わりに出力)

## 出力 (Excel)

モノトーン (黒・グレー・白) のみ。Meiryo UI、細い罫線、濃いグレーの見出し + 白文字、目盛線なし、見出し行と左 4 列の固定、オートフィルター。

| シート | 内容 |
|---|---|
| サマリ | 対象フォルダ・compose・タスク定義、診断要否の件数、サービスごと・区分ごとの件数、判定のしかた |
| 一覧 | 全行 (サービス、区分、名称、バージョン、セットアップ状態、利用可否、診断要否、評価理由、利用可否の根拠、導入方法、配置先、定義元 (ファイル:行)、イメージ/ステージ、実機確認、備考) |
| 診断対象(必要) | 診断要否が「必要」の行だけ |
| 要確認 | 「要確認」の行だけ |
| Dockerfile命令 | 解析した命令と、それぞれから何行出力したか |
| 検出メッセージ | 警告 (COPY 元が無い等) と情報 |

- バージョンはファイル名・タグ・URL・変数・pom など根拠があるときだけ出し、根拠を併記します。分からないものは **「不明」** (推測しません)。
- パスワード等の値 (名前が `*PASSWORD*` `*SECRET*` `*TOKEN*` 等) は `****` に伏せて出力します。

## 検出対象

- **compose**: services / build (context・dockerfile・target・args) / image / ports / expose / environment / env_file / healthcheck、`.env` と `${VAR:-default}` の展開、YAML のアンカー・マージキー
- **Dockerfile**: マルチステージ (最終ステージ・`--target`・`COPY --from`)、ARG / ENV、継続行・ヒアドキュメント・`# escape=`、`.dockerignore`、compose 内でビルドしたイメージを別サービスの FROM に使う構成 (中間イメージの行を継承)
- **RUN の中身**: dnf / microdnf / yum / rpm (導入・削除)、curl / wget、unzip / tar、chmod、rm、mv / cp、ln、useradd / groupadd、pip / npm、mvn / gradle、`jboss-cli.sh` (`--file` / `--commands`)、`add-user.sh`、keytool、update-ca-trust、`sed -i` やリダイレクトによる設定変更
- **EAP**: ベース同梱 (Red Hat EAP イメージ) か zip 展開か、JBOSS_HOME、モジュール (`module.xml`)、JDBC ドライバ、デプロイメント (`.war` / `.ear` / `.jar`、`.skipdeploy` 等のマーカー)、CLI スクリプトの変更内容 (embed-server の有無)、`standalone*.xml` (データソース・ソケット・デプロイメントスキャナー)、起動時に使われるサーバー設定
- **Java エージェント**: `-javaagent` (JAVA_OPTS / JAVA_OPTS_APPEND 等) と、そのベースで変数が実際に読まれるか
- **既知のツール**: AWS CLI v2、jq、X-Ray デーモン、CloudWatch エージェント、ADOT / OpenTelemetry / Datadog / New Relic エージェント、session-manager-plugin、tini など
- **その他**: 証明書・鍵、スクリプト、ユーザー / グループ、公開ポート (注意が必要なポート: 9990 / 9993 / 8787 / 5005 / 22)、実行ユーザー、起動コマンド、ヘルスチェック
- **ECS タスク定義** (`*taskdef*.json` / `*task-definition*.json` など): image、portMappings、environment / secrets、healthCheck、readonlyRootFilesystem、initProcessEnabled など。containerDefinitions の名前で compose のサービスと対応付けます。

## セットアップ状態と利用可否

| セットアップ状態 | 意味 |
|---|---|
| 導入済み / 導入済み (ベース同梱) | 最終イメージにある |
| 削除済み | 後の `RUN rm` / `dnf remove` 等で消えている |
| 最終イメージに含まれない | ビルド用ステージにだけある |
| 実体なし | COPY 元などがビルドコンテキストに無い (このままではビルド失敗) |
| コピーのみ | 置いてあるが、実行・展開している箇所が無い |
| 適用済み (ビルド時) | CLI・設定変更をビルド時に適用 |
| 上書き済み | 後の ENV で値が置き換わった |

利用可否は **利用可能** (実体があり、PATH・実行権限・起動コマンド・設定からの参照などの根拠がある) / **条件付き** (実体はあるが使われる根拠が見つからない、または ECS 側の設定次第) / **利用不可** (削除・欠落・最終イメージ外) / **設定済み** (設定値の行) / **不明**。
根拠は「利用可否の根拠」列に、参照している箇所 (ファイル:行) と一緒に出力します。

## 評価ルール (診断要否)

| 診断要否 | 対象 |
|---|---|
| **不要** | ベースイメージ (UBI / OpenJDK / JBoss EAP の Red Hat イメージ) と、それに同梱のもの。Dockerfile で導入したミドルウェア本体 (OpenJDK RPM・EAP の zip 展開) と、その更新。後で削除したもの、最終イメージに含まれないもの |
| **必要** | Dockerfile で意図的に追加・変更したもの: OS パッケージ、ツール、Java エージェント、JDBC ドライバ・モジュール、デプロイメント、EAP の CLI・設定ファイル、スクリプト、証明書、公開ポート、JAVA_OPTS 等の変更 |
| **要確認** | 静的には判断できない・注意が必要なもの: 実体の無い COPY、外部イメージ (サイドカー)、平文の機密情報、管理・デバッグ用ポート、出所不明のファイル、実機との不一致 |
| **参考** | 構成情報: 環境変数、実行ユーザー、起動コマンド、compose / ECS の設定値 |

ルールは `config\InventoryRules.psd1` で調整できます (ベースイメージと同梱物、ミドルウェアのパッケージ・アーカイブ、EAP 同梱モジュールのパターン、既知のツール、JDBC ドライバ、デバッグ用ツール、注意が必要なポート、機密情報の名前・ファイル名、既定の PATH / JBOSS_HOME など)。

## 実機との照合 (任意)

静的解析を実機で裏付けたい場合に使います。スクリプトは読み取りのみで、コンテナの中身は変更しません。

1. ツールを実行すると `output\check_<サービス>_<日時>.sh` ができる (一覧のパスとコマンドを確認する内容入り。`tools\collect-container-facts.sh` でも可)。
2. コンテナ内で実行し、タブ区切りの出力を保存する。
   - ECS Exec: `aws ecs execute-command --cluster <クラスター> --task <タスクID> --container <コンテナ名> --interactive --command "/bin/sh"` で入り、スクリプトの内容を貼り付けて実行、出力を `facts_app.tsv` に保存
   - docker: `docker run --rm -i --entrypoint /bin/sh <イメージ> -s < check_app_xxx.sh > facts_app.tsv`
   - 素のベースイメージでも同様に実行すると `-Baseline` に使えます。
3. `Run-ContainerInventory.bat -Path C:\work\my-ecs-build -Evidence facts_app.tsv -Baseline facts_base.tsv`

「実機確認」列に 確認済み / 実機に無し などが入り、rpm の版数が分かる行はバージョンが「(実機)」付きで埋まります。
ビルド一式に無い RPM (依存関係で追加されたもの)・モジュール・デプロイメントも行として追加されます。

## 制限事項

- 静的解析のため、ベースイメージの中身、`RUN` で実行したスクリプトの結果、ビルドステージで生成された成果物 (war 等) の中身、ダウンロードしたファイルの中身は確認できません。
- RUN の解釈は代表的なコマンドのみです (シェルの条件分岐・ループ・関数の中は追いません)。
- compose の `extends`・`include`・プロファイル、複数の compose ファイルの高度なマージには対応していません (プライマリ + override のみ)。
- ECS タスク定義は JSON ファイルがビルド一式にある場合だけ読みます (CloudFormation / Terraform / CDK は対象外)。
- バージョンが根拠から分からないものは「不明」です。

## フォルダ構成

```
ECS_Container_Inventory_Tool/
  Run-ContainerInventory.bat         起動用 (CRLF)
  config/InventoryRules.psd1         判定ルール
  scripts/Invoke-ContainerInventory.ps1  本体 (エントリポイント)
  scripts/Inv*.ps1                   解析 (YAML / Dockerfile / RUN / 状態判定) と Excel 出力
  tools/collect-container-facts.sh   実機確認用 (POSIX sh、読み取りのみ)
  samples/synthetic_eap81_build/     合成サンプル (実在のシステムではありません)
  tests/Run-Tests.ps1                自動テスト (Excel・Pester 不要。模擬 Excel を使用)
  tests/fixtures/                    テスト用の合成データ
```

## テスト

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

`tests\MockExcel.cs` の模擬 Excel に書き出した内容 (シート構成・見出し・書式・モノトーン配色・条件付き書式) と、
サンプル・フィクスチャの判定結果を検証します。

## 未検証事項

- Windows PowerShell 5.1 での実行 (PowerShell 7.4 での実行と、5.1 非対応構文の静的チェックのみ実施)
- 実際の Excel (COM) への出力 (模擬 Excel と LibreOffice でのレンダリングで確認)
- 実際のビルド一式・実際のコンテナ (合成サンプルでのみ確認)
