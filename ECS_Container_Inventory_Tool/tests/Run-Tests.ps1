<#
.SYNOPSIS
  ECS コンテナ構成一覧ツールの自動テスト (Excel・Pester 不要)。Windows PowerShell 5.1 / PowerShell 7 のどちらでも動く。
.DESCRIPTION
  YAML / Dockerfile の解析、合成サンプルの判定結果、実機の確認結果の取り込み、
  Excel 出力 (tests\MockExcel.cs の模擬 Excel に書き出した内容) を検証する。
  実行: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$sep = [IO.Path]::DirectorySeparatorChar
function Join-Root { param([string]$Rel) return (Join-Path $root ($Rel.Replace('\', $sep))) }
foreach ($f in @('InvCommon.ps1', 'InvYaml.ps1', 'InvDockerfile.ps1', 'InvBuild.ps1', 'InvRun.ps1', 'InvAnalysis.ps1', 'InvStatus.ps1', 'InvWorkbook.ps1', 'InvCheckScript.ps1')) {
    . (Join-Root ('scripts\' + $f))
}
if (-not ('InvMock.Application' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'MockExcel.cs') }

$script:pass = 0; $script:fail = 0
function It {
    param([string]$Name, [scriptblock]$Body)
    try { & $Body; $script:pass++; Write-Host ("  [PASS] {0}" -f $Name) -ForegroundColor Green }
    catch { $script:fail++; Write-Host ("  [FAIL] {0}`n         {1}" -f $Name, $_.Exception.Message) -ForegroundColor Red }
}
function Assert-Equal { param($Expected, $Actual, [string]$What = '')
    if ([string]$Expected -ne [string]$Actual) { throw ("{0}: expected <{1}> but was <{2}>" -f $What, $Expected, $Actual) }
}
function Assert-True { param($Cond, [string]$What) if (-not $Cond) { throw "$What : expected true" } }

# 一時フォルダ
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('inv_test_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($tmp)

function Invoke-Tool {
    # ツール本体を模擬 Excel で実行し、CSV の行と模擬 Excel の内容 (JSON) を返す
    param([string]$Path, [string]$Name, [string[]]$Evidence, [string]$Baseline)
    $p = @{ Path = $Path; OutputDir = $tmp; OutputBaseName = $Name; Csv = $true; ExcelFactory = { New-Object InvMock.Application } }
    if ($Evidence) { $p['Evidence'] = $Evidence }
    if ($Baseline) { $p['Baseline'] = $Baseline }
    $out = & (Join-Root 'scripts\Invoke-ContainerInventory.ps1') @p 6>&1 2>&1 | Out-String
    $code = $LASTEXITCODE
    $csvPath = Join-Path $tmp ($Name + '.csv')
    $rows = @(); if (Test-Path $csvPath) { $rows = @(Import-Csv -Path $csvPath -Encoding UTF8) }
    $xlsx = Join-Path $tmp ($Name + '.xlsx')
    $wb = $null; if (Test-Path $xlsx) { $wb = [IO.File]::ReadAllText($xlsx, [Text.Encoding]::UTF8) | ConvertFrom-Json }
    return [pscustomobject]@{ Code = $code; Out = $out; Rows = $rows; Workbook = $wb; Dir = $tmp; Name = $Name }
}
function Get-Row {
    param($Result, [string]$Service, [string]$Category, [string]$NameLike)
    $m = @($Result.Rows | Where-Object { $_.'サービス' -eq $Service -and $_.'区分' -eq $Category -and $_.'名称' -like $NameLike })
    if ($m.Count -eq 0) { throw ("行が見つかりません: {0} / {1} / {2}" -f $Service, $Category, $NameLike) }
    return $m[0]
}
function Assert-Row {
    param($Row, [string]$State, [string]$Usable, [string]$Eval)
    if ($State) { Assert-True ($Row.'セットアップ状態' -like $State) ("{0}: セットアップ状態 '{1}' が '{2}' に一致しない" -f $Row.'名称', $Row.'セットアップ状態', $State) }
    if ($Usable) { Assert-Equal $Usable $Row.'利用可否' ($Row.'名称' + ' 利用可否') }
    if ($Eval) { Assert-Equal $Eval $Row.'診断要否' ($Row.'名称' + ' 診断要否') }
}

Write-Host ("PowerShell {0}" -f $PSVersionTable.PSVersion)

Write-Host 'YAML'
It 'アンカー・マージキー・フロー形式・ブロックスカラー・行番号を読める' {
    $y = @"
x-common: &common
  restart: always
  environment:
    TZ: Asia/Tokyo
services:
  web:
    <<: *common
    image: "nginx:1.27"   # comment
    ports: [ "8080:80", '9443:443' ]
    command: >
      sh -c
      'echo hi'
    labels:
      - "a=b"
"@
    $doc = ConvertFrom-InvYaml $y
    $web = Get-YChild (Get-YChild $doc 'services') 'web'
    Assert-Equal 'nginx:1.27' (Get-YText $web 'image') 'image'
    Assert-Equal 'always' (Get-YText $web 'restart') 'merge key'
    Assert-Equal 'Asia/Tokyo' (Get-YText (Get-YChild $web 'environment') 'TZ') 'nested merge'
    $ports = @(Get-YList (Get-YChild $web 'ports'))
    Assert-Equal 2 $ports.Count 'flow seq'
    Assert-Equal '9443:443' $ports[1].V 'flow item'
    Assert-True ((Get-YText $web 'command') -like "sh -c 'echo hi'*") ('folded: ' + (Get-YText $web 'command'))
    Assert-Equal 8 (Get-YLine $web 'image') 'line number'
}

Write-Host 'Dockerfile'
It '継続行・ヒアドキュメント・exec 形式・変数展開を解釈する' {
    $d = @"
# syntax=docker/dockerfile:1
ARG V=1.2
FROM example/base:`${V} AS b
RUN dnf install -y \
      jq \
    && dnf clean all
COPY <<EOF /etc/app.conf
key=value
EOF
ENTRYPOINT ["/bin/sh", "-c", "exec app"]
"@
    $ins = ConvertFrom-InvDockerfile $d   # 配列をそのまま返す (@() で包まない)
    Assert-Equal 5 $ins.Count 'instructions'
    Assert-Equal 'RUN' $ins[2].Keyword 'keyword'
    Assert-Equal 4 $ins[2].Line 'line'
    Assert-Equal 6 $ins[2].EndLine 'end line'
    Assert-Equal 1 $ins[3].Heredocs.Count 'heredoc'
    Assert-Equal 'key=value' $ins[3].Heredocs[0].Body 'heredoc body'
    $ef = ConvertFrom-InvExecForm $ins[4].Args
    Assert-Equal 3 @($ef).Count 'exec form'
    Assert-Equal 'example/base:1.2' (Expand-InvVariables 'example/base:${V}' @{ V = '1.2' }) 'expand'
    Assert-Equal 'x-def' (Expand-InvVariables '${NOPE:-x-def}' @{}) 'default'
}
It 'シェルの語・コマンドの分割' {
    $w = (Split-InvShellWords 'curl -fsSL "https://a/b c.zip" -o /tmp/x.zip')
    Assert-Equal 5 $w.Count 'words'
    Assert-Equal 'https://a/b c.zip' $w[2] 'quoted'
    $c = (Split-InvShellCommands 'set -e; a && b || c | d')
    Assert-True ($c.Count -ge 4) ('commands: ' + $c.Count)
}
It '全角は 2 文字分の幅として数える・機密情報を伏せる' {
    Assert-Equal 7 (Get-InvTextWidth 'abc日本') 'width'
    $h = Hide-InvSecretInText 'DB_PASSWORD=changeit APP=1'
    Assert-True ($h -notlike '*changeit*') ('masked: ' + $h)
    Assert-True ($h -like '*APP=1*') 'other values kept'
}

Write-Host '合成サンプル (samples\synthetic_eap81_build)'
$r1 = Invoke-Tool (Join-Root 'samples\synthetic_eap81_build') 'sample'
It '正常終了して Excel・CSV・確認用スクリプトを出力する' {
    Assert-Equal 0 $r1.Code ('exit code; output: ' + $r1.Out)
    Assert-True ($r1.Rows.Count -gt 50) ('rows: ' + $r1.Rows.Count)
    Assert-True ($null -ne $r1.Workbook) 'workbook'
    Assert-True (Test-Path (Join-Path $tmp 'check_app_sample.sh')) 'check script'
    Assert-True ($r1.Out -like '*legacy-batch.war*') 'missing COPY source warning'
}
It 'ベースイメージ・ミドルウェアは「不要」' {
    Assert-Row (Get-Row $r1 'app' 'ベースイメージ' '*ubi-minimal:9.8') '導入済み*' '利用可能' '不要'
    Assert-Row (Get-Row $r1 'app' 'ミドルウェア' '*OpenJDK 21*') '' '利用可能' '不要'
    $eap = Get-Row $r1 'app' 'ミドルウェア' '*JBoss EAP*'
    Assert-Row $eap '' '利用可能' '不要'
    Assert-Equal '/opt/eap' $eap.'配置先 (コンテナ内)' 'JBOSS_HOME'
    Assert-True ($eap.'バージョン' -like '8.1.9*') ('version: ' + $eap.'バージョン')
}
It '後で削除したもの・ビルド用ステージのものは「不要」' {
    Assert-Row (Get-Row $r1 'app' 'インストーラ' '*jboss-eap-8.1.9.zip*') '削除済み' '利用不可' '不要'
    Assert-Row (Get-Row $r1 'app' 'ビルド処理' 'mvn*') '最終イメージに含まれない' '利用不可' '不要'
    $unz = @($r1.Rows | Where-Object { $_.'名称' -eq 'unzip' })
    Assert-Equal 2 $unz.Count 'unzip rows'
    Assert-Equal '削除済み' $unz[0].'セットアップ状態' 'unzip in base removed'
    Assert-Equal '導入済み' $unz[1].'セットアップ状態' 'unzip re-installed in app'
}
It '意図的に追加したものは「必要」' {
    Assert-Row (Get-Row $r1 'app' 'OSパッケージ' 'jq') '導入済み' '利用可能' '必要'
    $aws = Get-Row $r1 'app' 'ツール' 'AWS CLI v2'
    Assert-Row $aws '' '利用可能' '必要'
    Assert-Equal '2.17.20 (URL から)' $aws.'バージョン' 'version from URL'
    Assert-Row (Get-Row $r1 'app' 'JDBCドライバ' '*PostgreSQL*') '' '利用可能' '必要'
    Assert-Row (Get-Row $r1 'app' 'デプロイメント' 'app.war') '' '利用可能' '必要'
    Assert-Row (Get-Row $r1 'app' 'EAP設定(CLI)' 'datasource.cli') '適用済み*' '利用可能' '必要'
    Assert-Row (Get-Row $r1 'xray-daemon' '公開ポート' '2000/udp') '' '' '必要'
}
It '判断できないもの・注意点は「要確認」、バージョンは推測しない' {
    Assert-Row (Get-Row $r1 'app' 'デプロイメント' 'legacy-batch.war') '実体なし' '利用不可' '要確認'
    Assert-Row (Get-Row $r1 'app' '環境変数' 'DB_PASSWORD') '' '' '要確認'
    Assert-Row (Get-Row $r1 'app' '公開ポート' '9990/tcp') '' '' '要確認'
    Assert-Row (Get-Row $r1 'xray-daemon' '外部イメージ' '*aws-xray-daemon*') 'ビルド対象外' '' '要確認'
    Assert-Equal '不明' (Get-Row $r1 'app' 'OSパッケージ' 'jq').'バージョン' 'unknown version'
    Assert-Row (Get-Row $r1 'app' 'Javaエージェント' '*OpenTelemetry*') '' '条件付き' '必要'
    Assert-Row (Get-Row $r1 'app' 'スクリプト' 'debug-tools.sh') '' '条件付き' ''
}
It '機密情報の値は出力しない' {
    foreach ($r in $r1.Rows) { foreach ($p in $r.PSObject.Properties) { if ([string]$p.Value -like '*changeit*') { throw ("値が出力されている: {0} / {1}" -f $r.'名称', $p.Name) } } }
}
It '確認用スクリプトは LF・BOM なしで、パスとコマンドを含む' {
    $b = [IO.File]::ReadAllBytes((Join-Path $tmp 'check_app_sample.sh'))
    Assert-True (-not ($b[0] -eq 0xEF -and $b[1] -eq 0xBB)) 'no BOM'
    $t = [Text.Encoding]::UTF8.GetString($b)
    Assert-True ($t.IndexOf("`r") -lt 0) 'LF only'
    Assert-True ($t -like '*/opt/eap/standalone/deployments/ROOT.war*') 'paths'
    Assert-True ($t -match "INV_CMDS='[^']*\baws\b") 'cmds'
    Assert-True ($t -notmatch "INV_CMDS='[^']*procps-ng") 'package names are not commands'
}

Write-Host 'Excel 出力 (模擬 Excel)'
It 'シート構成・ヘッダー・ウィンドウ枠の固定・オートフィルター・目盛線なし' {
    $wb = $r1.Workbook
    $names = @($wb.sheets | ForEach-Object { $_.name })
    Assert-Equal 'サマリ,一覧,診断対象(必要),要確認,Dockerfile命令,検出メッセージ' ($names -join ',') 'sheets'
    Assert-Equal 'Meiryo UI' $wb.defaultFont 'font'
    $list = $wb.sheets[1]
    Assert-True (-not $list.gridlines) 'gridlines off'
    Assert-True $list.freeze 'freeze'
    Assert-Equal 1 $list.splitRow 'split row'
    Assert-Equal 1 @($list.autofilters).Count 'autofilter'
    $h = @($list.cells | Where-Object { $_.r -eq 1 } | Sort-Object c)
    Assert-Equal 'No' $h[0].v 'first header'
    Assert-Equal '診断要否' (@($h | Where-Object { $_.c -eq 8 })[0].v) 'eval column'
    Assert-Equal 4210752 $h[0].fill 'header fill (dark grey)'
    Assert-Equal 16777215 $h[0].fc 'header text (white)'
    Assert-Equal ($r1.Rows.Count) (@($list.cells | Where-Object { $_.c -eq 1 -and $_.r -gt 1 }).Count) 'one line per row'
}
It 'モノトーンの配色だけを使う' {
    foreach ($sh in $r1.Workbook.sheets) {
        foreach ($c in $sh.cells) {
            foreach ($k in @('fill', 'fc')) {
                $v = $c.$k
                if ($null -ne $v -and [int]$v -ge 0) { $r = [int]$v -band 0xFF; $g = ([int]$v -shr 8) -band 0xFF; $b = ([int]$v -shr 16) -band 0xFF; if ($r -ne $g -or $g -ne $b) { throw ("色付き: {0}!R{1}C{2} {3}={4}" -f $sh.name, $c.r, $c.c, $k, $v) } }
            }
        }
    }
}
It '「必要」「要確認」に条件付き書式がある' {
    $cfs = @($r1.Workbook.sheets[1].cfs)
    Assert-True ($cfs.Count -ge 2) ('cfs: ' + $cfs.Count)
    $txt = ($cfs | ConvertTo-Json -Depth 5 -Compress)
    Assert-True ($txt -like '*必要*') 'required format'
    Assert-True ($txt -like '*要確認*') 'check format'
}
It '「診断対象(必要)」「要確認」シートは該当行だけ' {
    $need = @($r1.Rows | Where-Object { $_.'診断要否' -eq '必要' }).Count
    $chk = @($r1.Rows | Where-Object { $_.'診断要否' -eq '要確認' }).Count
    Assert-Equal $need (@($r1.Workbook.sheets[2].cells | Where-Object { $_.c -eq 1 -and $_.r -gt 1 }).Count) 'required sheet'
    Assert-Equal $chk (@($r1.Workbook.sheets[3].cells | Where-Object { $_.c -eq 1 -and $_.r -gt 1 }).Count) 'check sheet'
}

Write-Host 'Red Hat の EAP ランタイムイメージ (compose なし)'
$r2 = Invoke-Tool (Join-Root 'tests\fixtures\rh_eap_image') 'rheap'
It 'eap81-openjdk21-runtime をベースにした Dockerfile だけのフォルダを解析できる' {
    Assert-Equal 0 $r2.Code ('exit code; output: ' + $r2.Out)
    $svc = 'rh_eap_image'
    Assert-Row (Get-Row $r2 $svc 'ミドルウェア' 'Red Hat JBoss EAP 8.1') '導入済み (ベース同梱)' '利用可能' '不要'
    Assert-Row (Get-Row $r2 $svc 'ミドルウェア' '*OpenJDK 21*') '' '' '不要'
    Assert-Row (Get-Row $r2 $svc 'OSパッケージ' 'tzdata') '導入済み' '' '必要'
    $war = Get-Row $r2 $svc 'デプロイメント' 'demo.war'
    Assert-Row $war '' '利用可能' '必要'
    Assert-Equal '/opt/server/standalone/deployments/demo.war' $war.'配置先 (コンテナ内)' 'deploy path'
    Assert-Row (Get-Row $r2 $svc '公開ポート' '8787/tcp') '' '' '要確認'
}
It 'ヒアドキュメントで作り、適用後に削除した CLI は「必要」のまま' {
    $cli = Get-Row $r2 'rh_eap_image' 'EAP設定(CLI)' 'tune.cli'
    Assert-Row $cli '適用済み*' '設定済み' '必要'
    Assert-True ($cli.'備考' -like '*max-post-size*') ('note: ' + $cli.'備考')
    Assert-True ($r2.Out -notlike '*COPY 元*') 'no bogus missing-source warning'
}

Write-Host '実機の確認結果の取り込み'
$r3 = Invoke-Tool (Join-Root 'samples\synthetic_eap81_build') 'evidence' -Evidence @((Join-Root 'tests\fixtures\evidence\app_facts.tsv')) -Baseline (Join-Root 'tests\fixtures\evidence\baseline_facts.tsv')
It '実機の版数・有無を「実機確認」列に照合する' {
    Assert-Equal 0 $r3.Code ('exit code; output: ' + $r3.Out)
    $jq = Get-Row $r3 'app' 'OSパッケージ' 'jq'
    Assert-Equal '1.6-17.el9.x86_64 (実機)' $jq.'バージョン' 'rpm version'
    Assert-True ($jq.'実機確認' -like '確認済み*') 'confirmed'
    $vim = Get-Row $r3 'app' 'OSパッケージ' 'vim-minimal'
    Assert-Row $vim '' '利用不可' '要確認'
    Assert-Equal '実機に無し' $vim.'実機確認' 'missing on host'
    Assert-Row (Get-Row $r3 'app' 'スクリプト' 'debug-tools.sh') '' '利用不可' '要確認'
    $unz = @($r3.Rows | Where-Object { $_.'名称' -eq 'unzip' })
    Assert-True ($unz[0].'実機確認' -like '*再導入*') ('removed then re-installed: ' + $unz[0].'実機確認')
}
It 'ベースラインと比べて依存関係で増えた RPM・出所不明のモジュールとデプロイを追加する' {
    Assert-Row (Get-Row $r3 'app' 'OSパッケージ（依存関係で追加）' 'oniguruma') '' '' '必要'
    Assert-Row (Get-Row $r3 'app' 'OSパッケージ（ベース同梱）' 'bash') '' '' '不要'
    Assert-Row (Get-Row $r3 'app' 'EAPモジュール' '*com.example.unknown') '' '' '要確認'
    Assert-Row (Get-Row $r3 'app' 'EAPモジュール' 'EAP 同梱モジュール 1 件') '' '' '不要'
    Assert-Row (Get-Row $r3 'app' 'デプロイメント' 'mystery.war') '' '' '要確認'
    Assert-True (@($r3.Rows | Where-Object { $_.'名称' -like '*.deployed' }).Count -eq 0) 'marker files are ignored'
}

Write-Host 'エラー処理'
It 'Excel が無い環境では CSV を出力して終了コード 4' {
    $out = & (Join-Root 'scripts\Invoke-ContainerInventory.ps1') -Path (Join-Root 'tests\fixtures\rh_eap_image') -OutputDir $tmp -OutputBaseName 'noexcel' -NoCheckScript -ExcelFactory { throw 'Excel がインストールされていません (テスト)' } 6>&1 2>&1 | Out-String
    Assert-Equal 4 $LASTEXITCODE ('exit code; ' + $out)
    Assert-True (Test-Path (Join-Path $tmp 'noexcel.csv')) 'fallback csv'
    $b = [IO.File]::ReadAllBytes((Join-Path $tmp 'noexcel.csv'))
    Assert-True ($b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) 'csv has BOM'
}
It '存在しないフォルダは終了コード 2' {
    $out = & (Join-Root 'scripts\Invoke-ContainerInventory.ps1') -Path (Join-Path $tmp 'no_such_dir') -OutputDir $tmp -NoExcel 6>&1 2>&1 | Out-String
    Assert-Equal 2 $LASTEXITCODE ('exit code; ' + $out)
}

try { [IO.Directory]::Delete($tmp, $true) } catch { }
Write-Host ''
Write-Host ("結果: {0} 件成功 / {1} 件失敗" -f $script:pass, $script:fail)
if ($script:fail -gt 0) { exit 1 }
exit 0
