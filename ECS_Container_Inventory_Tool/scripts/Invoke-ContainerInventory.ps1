<#
.SYNOPSIS
  docker compose のビルド一式 (UBI 9 + Red Hat build of OpenJDK 21 + JBoss EAP 8.1 など) を静的に解析し、
  ECS のタスクで動くコンテナにセットアップされるものを Excel の一覧にする。
.DESCRIPTION
  各行に「セットアップ状態」「利用可否と根拠」「セキュリティ診断の要否 (必要 / 要確認 / 不要 / 参考) と理由」を出力する。
  判定ルールは config\InventoryRules.psd1 で調整できる。Windows PowerShell 5.1 で動く (PowerShell 7 でも可)。
.PARAMETER Path
  ビルド一式のトップディレクトリ。省略するとフォルダ選択ダイアログを表示する。
.PARAMETER OutputDir
  出力先フォルダ。省略時はツールの output フォルダ。
.PARAMETER Evidence
  tools\collect-container-facts.sh (または生成された check_*.sh) を実機で実行した出力ファイル。指定すると「実機確認」列に照合結果が入る。
.PARAMETER Baseline
  同じスクリプトを素のベースイメージで実行した出力。依存関係で追加された RPM・同梱モジュールの判定に使う。
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\Invoke-ContainerInventory.ps1 -Path C:\work\my-ecs-build
#>
[CmdletBinding()]
param(
    [string]$Path,
    [string]$OutputDir,
    [string]$ConfigPath,
    [string[]]$ComposeFile,
    [string[]]$Evidence,
    [string]$Baseline,
    [switch]$NoExcel,
    [switch]$Csv,
    [switch]$NoCheckScript,
    [switch]$Open,
    # テスト用: Excel.Application の代わりに使うオブジェクトを返すスクリプトブロック
    [scriptblock]$ExcelFactory,
    # テスト用: 出力ファイル名を固定する (拡張子なし)
    [string]$OutputBaseName
)
$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
foreach ($f in @('InvCommon.ps1', 'InvYaml.ps1', 'InvDockerfile.ps1', 'InvBuild.ps1', 'InvRun.ps1', 'InvAnalysis.ps1', 'InvStatus.ps1', 'InvWorkbook.ps1', 'InvCheckScript.ps1')) {
    . (Join-Path $PSScriptRoot $f)
}

function Select-InvFolder {
    try { Add-Type -AssemblyName System.Windows.Forms } catch { throw 'フォルダ選択ダイアログを表示できません。-Path でフォルダを指定してください。' }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'docker compose のビルド一式のトップディレクトリを選択してください'
    $dlg.ShowNewFolderButton = $false
    try {
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        if ($dlg.ShowDialog($owner) -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
        return $dlg.SelectedPath
    } finally { $dlg.Dispose(); if ($owner) { $owner.Dispose() } }
}

function Resolve-InvFullPath {
    param([string]$P)
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($P)
}

try {
    if (-not $Path) {
        $Path = Select-InvFolder
        if (-not $Path) { Write-Host 'フォルダが選択されなかったため終了します。' -ForegroundColor Yellow; exit 1 }
    }
    $Path = Resolve-InvFullPath $Path
    if (-not [System.IO.Directory]::Exists($Path)) { throw "フォルダが見つかりません: $Path" }
    if (-not $ConfigPath) { $ConfigPath = Join-Path (Join-Path $toolRoot 'config') 'InventoryRules.psd1' }
    $ConfigPath = Resolve-InvFullPath $ConfigPath
    if (-not [System.IO.File]::Exists($ConfigPath)) { throw "判定ルールのファイルが見つかりません: $ConfigPath" }
    try { $config = Import-PowerShellDataFile -Path $ConfigPath } catch { throw "判定ルールのファイルを読み込めません ($ConfigPath): $($_.Exception.Message)" }
    foreach ($k in @('Evaluation', 'BaseImages', 'MiddlewarePackages', 'MiddlewareArchives', 'EapBundledModules', 'KnownTools', 'JdbcDrivers', 'SecretNamePatterns', 'SecretFilePatterns', 'DefaultPath')) {
        if (-not $config.ContainsKey($k)) { throw "判定ルールのファイルに $k がありません: $ConfigPath" }
    }
    if (-not $OutputDir) { $OutputDir = Join-Path $toolRoot 'output' }
    $OutputDir = Resolve-InvFullPath $OutputDir
    if (-not [System.IO.Directory]::Exists($OutputDir)) { [void][System.IO.Directory]::CreateDirectory($OutputDir) }
    $ev = @(); foreach ($e in @($Evidence)) { if ($e) { $ev += (Resolve-InvFullPath $e) } }
    $bl = @(); if ($Baseline) { $bl += (Resolve-InvFullPath $Baseline) }

    Write-Host ('解析中: {0}' -f $Path)
    $model = Invoke-InvInventory -Root $Path -Config $config -ComposeFile $ComposeFile -EvidencePath $ev -BaselinePath $bl
    foreach ($s in $model.Services) { Write-Host ('  サービス {0} : {1} ({2} 行)' -f $s.Name, $s.Role, $s.RowCount) }
    foreach ($m in $model.Messages) { if ($m.Level -in @('エラー', '警告')) { Write-Host ('  [{0}] {1} : {2}' -f $m.Level, $m.Where, $m.Text) -ForegroundColor Yellow } }
} catch {
    Write-Host ('解析できませんでした: {0}' -f $_.Exception.Message) -ForegroundColor Red
    exit 2
}

$name = $OutputBaseName
if (-not $name) {
    $leaf = ([System.IO.Path]::GetFileName($Path.TrimEnd('\', '/')) -replace '[\\/:*?"<>|\s]', '_')
    $name = 'ContainerInventory_{0}_{1}' -f $leaf, (Get-Date -Format 'yyyyMMdd_HHmmss')
}
$xlsx = Join-Path $OutputDir ($name + '.xlsx')
$csvPath = Join-Path $OutputDir ($name + '.csv')

if (-not $NoCheckScript) {
    foreach ($s in (Export-InvCheckScripts -Model $model -OutputDir $OutputDir -BaseName $name -ToolRoot $toolRoot)) { Write-Host ('実機確認用スクリプト: {0}' -f $s) }
}
if ($Csv -or $NoExcel) { Export-InvCsv $model $csvPath; Write-Host ('CSV: {0}' -f $csvPath) }
if ($NoExcel) { Write-Host '完了 (Excel は出力していません)。' -ForegroundColor Green; exit 0 }

$xl = $null; $wb = $null; $code = 0
try {
    if ($ExcelFactory) { $xl = & $ExcelFactory } else { $xl = New-InvExcelApplication }
    $wb = Export-InvWorkbook -Excel $xl -Model $model -OutputPath $xlsx -ConfigPath $ConfigPath
    Write-Host ('完了: {0}' -f $xlsx) -ForegroundColor Green
} catch {
    Write-Host ('Excel を出力できませんでした: {0}' -f $_.Exception.Message) -ForegroundColor Red
    Write-Verbose $_.ScriptStackTrace
    if (-not ($Csv)) { try { Export-InvCsv $model $csvPath; Write-Host ('代わりに CSV を出力しました: {0}' -f $csvPath) -ForegroundColor Yellow } catch { Write-Host $_.Exception.Message -ForegroundColor Red } }
    $code = 4
} finally {
    Close-InvExcelApplication -Excel $xl -Workbook $wb
}
if ($code -eq 0 -and $Open -and [System.IO.File]::Exists($xlsx)) { Start-Process -FilePath $xlsx }
exit $code
