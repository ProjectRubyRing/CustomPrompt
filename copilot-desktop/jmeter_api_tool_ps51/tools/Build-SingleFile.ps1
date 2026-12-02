<#
.SYNOPSIS
    src\*.ps1 を連結して、配布用の 1 ファイル（例: dist\jmeter_api_tool.ps1）を作ります（Windows PowerShell 5.1）。

.DESCRIPTION
    開発中は機能ごとに分けた小さな .ps1（Copilot に渡しやすい大きさ）で作業し、配布するときだけ 1 ファイルにします。
    - src フォルダ直下の *.ps1 を、ファイル名の序数順（00_ → 99_）に連結します。
    - 行全体が「#@@EMBED:相対パス@@」の行は、そのファイルの内容に置き換えます（spec\spec.json や cs\DcEngine.cs を
      ヒア文字列 @' ... '@ の中に埋め込むため）。埋め込む内容に、行頭が '@ の行があるとエラーにします。
    - 出力は UTF-8（BOM 付き）・CRLF です（Windows PowerShell 5.1 で日本語が化けないようにするため）。
    - 出力後に PowerShell のパーサで構文を確認し、エラーがあれば終了コード 1 で終わります。

.EXAMPLE
    .\tools\Build-SingleFile.ps1
.EXAMPLE
    .\tools\Build-SingleFile.ps1 -SrcDir .\src -OutFile .\dist\jmeter_api_tool.ps1 -RootDir .
#>
[CmdletBinding()]
param(
    [string]$SrcDir = '.\src',
    [string]$OutFile = '.\dist\jmeter_api_tool.ps1',
    [string]$RootDir = '.',
    [switch]$NoSectionComment
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Read-SourceText([string]$file) {
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $n = $bytes.Length
    if ($n -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $n - 3)
    }
    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    try { return $strict.GetString($bytes) }
    catch { throw ('UTF-8 として読めません（UTF-8 BOM 付きで保存してください）: ' + $file) }
}

$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RootDir)
$src = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SrcDir)
$out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
if (-not [System.IO.Directory]::Exists($src)) { throw ('src フォルダがありません: ' + $src) }

$files = New-Object System.Collections.Generic.List[string]
foreach ($f in [System.IO.Directory]::GetFiles($src, '*.ps1')) { $files.Add($f) }
$files.Sort([System.StringComparer]::Ordinal)
if ($files.Count -eq 0) { throw ('src に .ps1 がありません: ' + $src) }

$embedRx = New-Object System.Text.RegularExpressions.Regex '^\s*#@@EMBED:(.+?)@@\s*$'
$sb = New-Object System.Text.StringBuilder
$first = $true
foreach ($f in $files) {
    $text = (Read-SourceText $f).Replace("`r`n", "`n").Replace("`r", "`n")
    if (-not $NoSectionComment -and -not $first) {
        [void]$sb.Append('# ===== src\' + [System.IO.Path]::GetFileName($f) + " =====`n")
    }
    foreach ($line in $text.Split([char]10)) {
        $m = $embedRx.Match($line)
        if ($m.Success) {
            $embedPath = Join-Path $root $m.Groups[1].Value.Trim()
            if (-not [System.IO.File]::Exists($embedPath)) { throw ('埋め込むファイルがありません: ' + $embedPath + '（' + $f + '）') }
            $body = (Read-SourceText $embedPath).Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd([char]10)
            foreach ($bl in $body.Split([char]10)) {
                if ($bl.StartsWith("'@")) { throw ('埋め込むファイルに、行頭が ''@ の行があります（ヒア文字列が途中で終わります）: ' + $embedPath) }
            }
            [void]$sb.Append($body + "`n")
        } else {
            [void]$sb.Append($line + "`n")
        }
    }
    if (-not $text.EndsWith("`n")) { [void]$sb.Append("`n") }
    $first = $false
}

$result = $sb.ToString()
while ($result.EndsWith("`n`n")) { $result = $result.Substring(0, $result.Length - 1) }
$result = $result.Replace("`n", "`r`n")

$outDir = [System.IO.Path]::GetDirectoryName($out)
if (-not [System.IO.Directory]::Exists($outDir)) { [void][System.IO.Directory]::CreateDirectory($outDir) }
[System.IO.File]::WriteAllText($out, $result, (New-Object System.Text.UTF8Encoding($true)))

$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($result, [ref]$tokens, [ref]$errors)
$lineCount = $result.Split([char]10).Length
$sha = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash
Write-Host ('[INFO] 連結: ' + $files.Count + ' ファイル → ' + $out)
Write-Host ('[INFO] 行数: ' + $lineCount + ' / SHA256: ' + $sha)
Write-Host ('[INFO] 実行中の PowerShell: ' + $PSVersionTable.PSVersion.ToString() + '（構文確認は Windows PowerShell 5.1 で行ってください）')
if (@($errors).Count -gt 0) {
    foreach ($e in $errors) { Write-Host ('[ERROR] ' + $e.Extent.StartLineNumber + ' 行目: ' + $e.Message) -ForegroundColor Red }
    exit 1
}
Write-Host '[INFO] 構文エラーはありません'
exit 0
