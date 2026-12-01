<#
.SYNOPSIS
    Microsoft Copilot アプリに添付するためのファイルを作ります（Windows PowerShell 5.1）。

.DESCRIPTION
    Copilot アプリのチャット添付は .ps1 を受け付けないため、ソースを .txt に変換して出力します。
    - 既定: 指定した .ps1 などを、関数の境目で MaxLines 行以下に分割し「元の名前.partNN.ps1.txt」で出力します。
      各パートの先頭に、元ファイル名と行範囲を書いたヘッダを付けます（Copilot が行番号で会話できるようにするため）。
    - -IndexOnly: 関数の索引（関数名・行範囲・引数・直前のコメント）だけを「元の名前.index.md」で出力します。
      依存モジュールは本文ではなく索引だけを渡し、コンテキストを節約するために使います。
    出力は UTF-8（BOM なし）・LF です。元ファイルは変更しません。

.PARAMETER Path
    対象のファイルまたはフォルダ（複数可）。フォルダの場合は直下の対象拡張子のファイルを処理します。

.PARAMETER OutDir
    出力先フォルダ。既定は .\_copilot_upload（毎回作り直す場合は -Clean）。

.PARAMETER MaxLines
    1 パートの最大行数。既定 1200。

.EXAMPLE
    .\tools\Export-CopilotUpload.ps1 -Path .\src\50_Jmx.Builder.ps1
.EXAMPLE
    .\tools\Export-CopilotUpload.ps1 -Path .\src -IndexOnly -Clean
.EXAMPLE
    .\tools\Export-CopilotUpload.ps1 -Path .\src\51_Jmx.Perf.ps1 -MaxLines 800 -AddLineNumbers
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$Path,
    [string]$OutDir = '.\_copilot_upload',
    [ValidateRange(100, 20000)][int]$MaxLines = 1200,
    [switch]$IndexOnly,
    [switch]$AddLineNumbers,
    [switch]$Clean
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:TargetExt = @('.ps1', '.psm1', '.psd1', '.cs', '.bat', '.cmd', '.jmx', '.xml', '.properties', '.sh', '.json', '.csv')
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# BOM → UTF-8 → CP932 の順に判別して文字列にする
function Read-SourceText([string]$file) {
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $n = $bytes.Length
    if ($n -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $n - 3)
    }
    if ($n -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $n - 2)
    }
    try {
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        return $strict.GetString($bytes)
    } catch {
        return [System.Text.Encoding]::GetEncoding(932).GetString($bytes)
    }
}

function Get-TargetFiles([string[]]$paths) {
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($p in $paths) {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)
        if ([System.IO.Directory]::Exists($full)) {
            foreach ($f in [System.IO.Directory]::GetFiles($full)) {
                $ext = [System.IO.Path]::GetExtension($f).ToLowerInvariant()
                if ($script:TargetExt -contains $ext) { $list.Add($f) }
            }
        } elseif ([System.IO.File]::Exists($full)) {
            $list.Add($full)
        } else {
            throw ('見つかりません: ' + $p)
        }
    }
    $list.Sort([System.StringComparer]::OrdinalIgnoreCase)
    return , $list
}

# トップレベルの関数（入れ子でないもの）の一覧
function Get-TopFunctions([string]$text) {
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    $pred = { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }
    $funcs = @($ast.FindAll($pred, $false))
    return @{ Funcs = $funcs; ErrorCount = @($errors).Count }
}

# 関数の直前に続く # コメント行の先頭行番号（1 始まり）
function Get-CommentStart([string[]]$lines, [int]$startLine) {
    $i = $startLine - 1
    while ($i -ge 1 -and $lines[$i - 1].TrimStart().StartsWith('#')) { $i-- }
    return ($i + 1)
}

function Get-ParamText($f) {
    $params = $null
    if ($null -ne $f.Parameters) { $params = $f.Parameters }
    elseif ($null -ne $f.Body.ParamBlock) { $params = $f.Body.ParamBlock.Parameters }
    if ($null -eq $params) { return '' }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($p in $params) {
        $t = $p.Name.VariablePath.UserPath
        $typeName = ''
        foreach ($a in $p.Attributes) {
            if ($a -is [System.Management.Automation.Language.TypeConstraintAst]) { $typeName = '[' + $a.TypeName.Name + ']' }
        }
        $s = $typeName + '$' + $t
        if ($null -ne $p.DefaultValue) { $s += ' = ' + $p.DefaultValue.Extent.Text }
        $parts.Add($s)
    }
    return ($parts -join ', ')
}

function Write-Index([string]$file, [string]$text, [string]$outDir) {
    $lines = $text.Replace("`r`n", "`n").Split([char]10)
    $sb = New-Object System.Text.StringBuilder
    $name = [System.IO.Path]::GetFileName($file)
    [void]$sb.AppendLine('# 関数索引: ' + $name)
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('総行数: ' + $lines.Length + ' / 作成: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    [void]$sb.AppendLine('')
    $info = Get-TopFunctions $text
    if ($info.ErrorCount -gt 0) { [void]$sb.AppendLine('> 注意: 構文エラーが ' + $info.ErrorCount + ' 件あります（索引が不完全な可能性があります）'); [void]$sb.AppendLine('') }
    [void]$sb.AppendLine('| 関数 | 行 | 行数 | 引数 | 説明（直前のコメント） |')
    [void]$sb.AppendLine('|---|---|---|---|---|')
    foreach ($f in $info.Funcs) {
        $s = $f.Extent.StartLineNumber
        $e = $f.Extent.EndLineNumber
        $cs = Get-CommentStart $lines $s
        $desc = ''
        for ($j = $cs; $j -lt $s; $j++) {
            $c = $lines[$j - 1].Trim().TrimStart('#').Trim()
            if ($c -and $c -notmatch '^[-=]{5,}') { $desc = $c; break }
        }
        $row = '| ' + $f.Name + ' | ' + $s + '-' + $e + ' | ' + ($e - $s + 1) + ' | ' + (Get-ParamText $f).Replace('|', '\|') + ' | ' + $desc.Replace('|', '\|') + ' |'
        [void]$sb.AppendLine($row)
    }
    $out = Join-Path $outDir ($name + '.index.md')
    [System.IO.File]::WriteAllText($out, $sb.ToString().Replace("`r`n", "`n"), $script:Utf8NoBom)
    Write-Host ('[INFO] 索引: ' + $out + '（関数 ' + @($info.Funcs).Count + ' 件）')
}

function Write-Parts([string]$file, [string]$text, [string]$outDir) {
    $lines = $text.Replace("`r`n", "`n").Split([char]10)
    $total = $lines.Length
    $name = [System.IO.Path]::GetFileName($file)
    $ext = [System.IO.Path]::GetExtension($file).ToLowerInvariant()
    # 切ってよい行（関数の直前コメントの先頭）。.ps1 系以外は境目なし
    $cuts = New-Object System.Collections.Generic.List[int]
    if ($ext -eq '.ps1' -or $ext -eq '.psm1') {
        $info = Get-TopFunctions $text
        foreach ($f in $info.Funcs) { $cuts.Add((Get-CommentStart $lines $f.Extent.StartLineNumber)) }
    }
    $ranges = New-Object System.Collections.Generic.List[object]
    $start = 1
    while ($start -le $total) {
        $limit = $start + $MaxLines - 1
        if ($limit -ge $total) { $ranges.Add(@($start, $total, $false)); break }
        $best = 0
        foreach ($c in $cuts) { if ($c -gt $start -and $c -le $limit + 1 -and $c -gt $best) { $best = $c } }
        if ($best -gt 0) { $ranges.Add(@($start, ($best - 1), $false)); $start = $best }
        else { $ranges.Add(@($start, $limit, $true)); $start = $limit + 1 }
    }
    $k = 1
    foreach ($r in $ranges) {
        $sb = New-Object System.Text.StringBuilder
        $note = ''
        if ($r[2]) { $note = ' ※関数の途中で分割（次のパートに続く）' }
        [void]$sb.AppendLine('# ===== ' + $name + ' パート ' + $k + '/' + $ranges.Count + ' : ' + $r[0] + '-' + $r[1] + ' 行目（全 ' + $total + ' 行）' + $note + ' =====')
        for ($i = $r[0]; $i -le $r[1]; $i++) {
            if ($AddLineNumbers) { [void]$sb.Append(($i.ToString().PadLeft(6)) + ': ') }
            [void]$sb.AppendLine($lines[$i - 1])
        }
        $suffix = ''
        if ($ranges.Count -gt 1) { $suffix = '.part' + $k.ToString('00') }
        $outName = [System.IO.Path]::GetFileNameWithoutExtension($name) + $suffix + $ext + '.txt'
        $out = Join-Path $outDir $outName
        [System.IO.File]::WriteAllText($out, $sb.ToString().Replace("`r`n", "`n"), $script:Utf8NoBom)
        Write-Host ('[INFO] ' + $out + '（' + $r[0] + '-' + $r[1] + ' 行）')
        $k++
    }
}

$outFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if ($Clean -and [System.IO.Directory]::Exists($outFull)) { Remove-Item -LiteralPath $outFull -Recurse -Force }
if (-not [System.IO.Directory]::Exists($outFull)) { [void][System.IO.Directory]::CreateDirectory($outFull) }

$files = Get-TargetFiles $Path
foreach ($f in $files) {
    $text = Read-SourceText $f
    if ($IndexOnly) { Write-Index $f $text $outFull } else { Write-Parts $f $text $outFull }
}
$count = @([System.IO.Directory]::GetFiles($outFull)).Count
Write-Host ('[INFO] 出力先: ' + $outFull + '（' + $count + ' ファイル）')
if ($count -gt 20) { Write-Host '[WARN] Copilot の 1 つの会話に添付できるのは 20 ファイルまでです。会話を分けるか対象を絞ってください。' -ForegroundColor Yellow }
