# 合成サンプル: UBI 9.8 + Red Hat build of OpenJDK 21 + JBoss EAP 8.1.9 の compose ビルド一式

**このフォルダは動作確認用に作った合成データです。実在のシステムのものではなく、このままではビルドできません。**
(EAP のインストーラ・JDBC ドライバ・証明書は中身のないダミーファイルです。)

ツールの判定を一通り確認できるよう、意図的に次のものを含めています。

| 内容 | 期待される判定 |
|---|---|
| `eap-base`: UBI 9 minimal 9.8 に OpenJDK 21 (RPM) と EAP 8.1.9 (zip) を導入した中間イメージ | ベース・ミドルウェアは「不要」 |
| `unzip` を入れて展開後に削除 | 「削除済み」「不要」 |
| `app`: ビルド用ステージ (Maven) とアプリ用ステージのマルチステージ | ビルド用ステージは「最終イメージに含まれない」 |
| jq / procps-ng / vim-minimal、AWS CLI v2、ADOT Java エージェント | 「必要」 (vim-minimal は使用箇所なしの注記) |
| PostgreSQL JDBC ドライバのモジュール、CLI でのデータソース追加、standalone-ecs.xml | 「必要」 |
| ROOT.war (ビルドステージの生成物) | 「必要」 |
| ビルドコンテキストに無い `extra/legacy-batch.war` | 「実体なし」「要確認」 |
| 使われていない `debug-tools.sh` | 「必要」(利用可否は「条件付き」) |
| Dockerfile に平文で書いた `DB_PASSWORD`、管理ポート 9990 | 「要確認」 (値は出力しない) |
| `xray-daemon` サイドカー (外部イメージ) | 「要確認」 |
| `ecs/taskdef.json` (ECS タスク定義) | ポートの利用可否の根拠 |
