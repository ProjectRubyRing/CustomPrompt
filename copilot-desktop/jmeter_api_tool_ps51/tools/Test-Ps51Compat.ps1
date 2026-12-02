<#
.SYNOPSIS
    Copilot が書いた .ps1 に、Windows PowerShell 5.1 で動かない書き方や、5.1 で挙動が変わる書き方がないかを調べます。

.DESCRIPTION
    Windows PowerShell 5.1 でも PowerShell 7 でも実行できます（5.1 で実行すると、PS7 専用構文は構文エラーとして検出されます）。
    検査内容（Level = Error は修正必須、Warn は確認が必要）:
      - 文字コード: 非 ASCII 文字を含むのに BOM が無い（5.1 は ANSI（CP932）として読み、文字化けする）  … Error
      - 構文エラー                                                                                    … Error
      - PS7 専用の演算子: 三項演算子 ? :、??、??=、?.、?[]、&&、||                                       … Error
      - PS7 専用のパラメータ・コマンド: ForEach-Object -Parallel、Join-Path -AdditionalChildPath、
        ConvertFrom-Json -AsHashtable / -Depth、Get-Content / Set-Content -AsByteStream、
        -Encoding utf8BOM / utf8NoBOM、Test-Json、Get-Error、Start-ThreadJob、$IsWindows 等               … Error
      - 5.1 で挙動が変わるもの: Out-File / Set-Content / Add-Content -Encoding UTF8（BOM 付きになる）、
        ConvertTo-Json の -Depth 省略（既定 2 で切り捨て）、Invoke-WebRequest の -UseBasicParsing 省略、
        .Split('複数文字') （.NET Framework では文字の配列として分割）、.Contains(x, 比較方法) 等         … Warn
    終了コード: Error が 1 件以上なら 1、それ以外は 0。

.EXAMPLE
    .\tools\Test-Ps51Compat.ps1 -Path .\src
.EXAMPLE
    .\tools\Test-Ps51Compat.ps1 -Path .\dist\jmeter_api_tool.ps1 -ErrorOnly
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$Path,
    [switch]$ErrorOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Findings = New-Object System.Collections.Generic.List[object]

function Add-Finding([string]$file, [int]$line, [string]$level, [string]$rule, [string]$message) {
    $script:Findings.Add([pscustomobject]@{
            File    = [System.IO.Path]::GetFileName($file)
            Line    = $line
            Level   = $level
            Rule    = $rule
            Message = $message
        })
}

function Get-TargetFiles([string[]]$paths) {
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($p in $paths) {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)
        if ([System.IO.Directory]::Exists($full)) {
            foreach ($f in [System.IO.Directory]::GetFiles($full, '*.ps*1', [System.IO.SearchOption]::AllDirectories)) { $list.Add($f) }
        } elseif ([System.IO.File]::Exists($full)) {
            $list.Add($full)
        } else {
            throw ('見つかりません: ' + $p)
        }
    }
    return , $list
}

# PS7 で追加された演算子のトークン種別（5.1 の列挙体には無いので名前で比べる）
$script:Ps7TokenKinds = @{
    'QuestionMark'           = '三項演算子 ? : は PS7 専用です。if / else で書いてください'
    'QuestionQuestion'       = 'null 合体演算子 ?? は PS7 専用です。if ($null -eq $x) で書いてください'
    'QuestionQuestionEquals' = '??= は PS7 専用です'
    'QuestionDot'            = '?. は PS7 専用です'
    'QuestionLBracket'       = '?[] は PS7 専用です'
    'AndAnd'                 = '&& は PS7 専用です。if ($LASTEXITCODE -eq 0) などで書いてください'
    'OrOr'                   = '|| は PS7 専用です'
}

# コマンド名 → @(パラメータ名, レベル, メッセージ)
$script:ParamRules = @(
    @('ForEach-Object', 'Parallel', 'Error', 'ForEach-Object -Parallel は PS7 専用です（5.1 では Runspace プールを使う）'),
    @('%', 'Parallel', 'Error', 'ForEach-Object -Parallel は PS7 専用です'),
    @('Join-Path', 'AdditionalChildPath', 'Error', 'Join-Path -AdditionalChildPath は PS7 専用です。Join-Path を入れ子にするか [System.IO.Path]::Combine を使ってください'),
    @('ConvertFrom-Json', 'AsHashtable', 'Error', 'ConvertFrom-Json -AsHashtable は PS7 専用です'),
    @('ConvertFrom-Json', 'Depth', 'Error', 'ConvertFrom-Json -Depth は PS7 専用です'),
    @('ConvertFrom-Json', 'NoEnumerate', 'Error', 'ConvertFrom-Json -NoEnumerate は PS7 専用です'),
    @('Get-Content', 'AsByteStream', 'Error', '-AsByteStream は PS7 専用です。[System.IO.File]::ReadAllBytes を使ってください'),
    @('Set-Content', 'AsByteStream', 'Error', '-AsByteStream は PS7 専用です。[System.IO.File]::WriteAllBytes を使ってください'),
    @('Add-Content', 'AsByteStream', 'Error', '-AsByteStream は PS7 専用です'),
    @('Select-String', 'Raw', 'Error', 'Select-String -Raw は PS7 専用です'),
    @('ConvertTo-Csv', 'UseQuotes', 'Error', '-UseQuotes は PS7 専用です'),
    @('Export-Csv', 'UseQuotes', 'Error', '-UseQuotes は PS7 専用です'),
    @('Get-Date', 'AsUTC', 'Error', 'Get-Date -AsUTC は PS7 専用です。(Get-Date).ToUniversalTime() を使ってください'),
    @('Invoke-RestMethod', 'SkipCertificateCheck', 'Error', '-SkipCertificateCheck は PS7 専用です'),
    @('Invoke-WebRequest', 'SkipCertificateCheck', 'Error', '-SkipCertificateCheck は PS7 専用です')
)
$script:Ps7Commands = @{
    'Test-Json'       = 'Test-Json は PS7 専用です'
    'Get-Error'       = 'Get-Error は PS7 専用です'
    'Start-ThreadJob' = 'Start-ThreadJob は 5.1 に標準では入っていません'
    'Remove-Alias'    = 'Remove-Alias は PS6 以降です。Remove-Item Alias:名前 を使ってください'
}
$script:Ps7Vars = @('IsWindows', 'IsLinux', 'IsMacOS', 'IsCoreCLR', 'PSStyle')

function Get-ParamNames($cmd) {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($e in $cmd.CommandElements) {
        if ($e -is [System.Management.Automation.Language.CommandParameterAst]) { $names.Add($e.ParameterName) }
    }
    return , $names
}

function Test-ParamMatch([System.Collections.Generic.List[string]]$names, [string]$full) {
    # 省略形（-Para など）にも一致させる
    foreach ($n in $names) {
        if ($n.Length -ge 2 -and $full.StartsWith($n, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-ParamValueText($cmd, [string]$param) {
    $els = $cmd.CommandElements
    for ($i = 0; $i -lt $els.Count; $i++) {
        $e = $els[$i]
        if ($e -is [System.Management.Automation.Language.CommandParameterAst] -and $param.StartsWith($e.ParameterName, [System.StringComparison]::OrdinalIgnoreCase) -and $e.ParameterName.Length -ge 2) {
            if ($null -ne $e.Argument) { return $e.Argument.Extent.Text }
            if ($i + 1 -lt $els.Count) { return $els[$i + 1].Extent.Text }
        }
    }
    return $null
}

function Test-TokenList([string]$file, $tokenList) {
    # 展開可能文字列（ヒア文字列を含む）の $() 内のトークンは NestedTokens に入るので再帰的に検査する
    if ($null -eq $tokenList) { return }
    foreach ($t in $tokenList) {
        $kind = $t.Kind.ToString()
        if ($script:Ps7TokenKinds.ContainsKey($kind)) { Add-Finding $file $t.Extent.StartLineNumber 'Error' 'Ps7Operator' $script:Ps7TokenKinds[$kind] }
        if ($t -is [System.Management.Automation.Language.StringExpandableToken]) { Test-TokenList $file $t.NestedTokens }
    }
}

# Join-Path の Windows PowerShell 5.1 のパラメータ集合（本体 + 共通パラメータ）と別名。
# AdditionalChildPath / ProgressAction / LiteralPath / WhatIf / Confirm は 5.1 の Join-Path には無い。
# InformationAction の別名は、5.1 当時の ia と、現行のドキュメントに出る infa の両方を認める。
$script:JoinPathParamDefs = @(
    @{ Name = 'Path'; IsSwitch = $false; IsPath = $true; IsChildPath = $false; Aliases = @('PSPath') },
    @{ Name = 'ChildPath'; IsSwitch = $false; IsPath = $false; IsChildPath = $true; Aliases = @() },
    @{ Name = 'Resolve'; IsSwitch = $true; IsPath = $false; IsChildPath = $false; Aliases = @() },
    @{ Name = 'Credential'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @() },
    @{ Name = 'UseTransaction'; IsSwitch = $true; IsPath = $false; IsChildPath = $false; Aliases = @('usetx') },
    @{ Name = 'Verbose'; IsSwitch = $true; IsPath = $false; IsChildPath = $false; Aliases = @('vb') },
    @{ Name = 'Debug'; IsSwitch = $true; IsPath = $false; IsChildPath = $false; Aliases = @('db') },
    @{ Name = 'ErrorAction'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('ea') },
    @{ Name = 'WarningAction'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('wa') },
    @{ Name = 'InformationAction'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('ia', 'infa') },
    @{ Name = 'ErrorVariable'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('ev') },
    @{ Name = 'WarningVariable'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('wv') },
    @{ Name = 'InformationVariable'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('iv') },
    @{ Name = 'OutVariable'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('ov') },
    @{ Name = 'OutBuffer'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('ob') },
    @{ Name = 'PipelineVariable'; IsSwitch = $false; IsPath = $false; IsChildPath = $false; Aliases = @('pv') }
)

# 5.1 のバインドと同じく、パラメータ名と別名に対する一意な接頭辞だけを採用する（曖昧・未知は $null）
function Resolve-JoinPathParameter([string]$used) {
    if ([string]::IsNullOrEmpty($used)) { return $null }
    $hits = New-Object System.Collections.Generic.List[object]
    foreach ($p in $script:JoinPathParamDefs) {
        $ok = $false
        if ($p.Name.StartsWith($used, [System.StringComparison]::OrdinalIgnoreCase)) { $ok = $true }
        else {
            foreach ($al in $p.Aliases) {
                if ($al.StartsWith($used, [System.StringComparison]::OrdinalIgnoreCase)) { $ok = $true; break }
            }
        }
        if ($ok) { $hits.Add($p) }
    }
    if ($hits.Count -eq 1) { return $hits[0] }
    return $null
}

function Get-JoinPathArgAnalysis($cmd) {
    # 本当の位置引数の数と、5.1 で許される位置引数の上限（Path / ChildPath を名前付きで指定済みなら減らす）を返す
    $els = $cmd.CommandElements
    $positional = 0
    $namedPath = $false
    $namedChild = $false
    $i = 1
    while ($i -lt $els.Count) {
        $e = $els[$i]
        if ($e -is [System.Management.Automation.Language.CommandParameterAst]) {
            $def = Resolve-JoinPathParameter $e.ParameterName
            $isSwitch = $false
            if ($null -ne $def) {
                $isSwitch = [bool]$def.IsSwitch
                if ([bool]$def.IsPath) { $namedPath = $true }
                if ([bool]$def.IsChildPath) { $namedChild = $true }
            }
            # 値付きパラメータで、AST に値がくっついていないときは次の要素を値として読み飛ばす
            if ($null -eq $e.Argument -and -not $isSwitch) { $i++ }
        } else {
            $positional++
        }
        $i++
    }
    $allowed = 2
    if ($namedPath) { $allowed-- }
    if ($namedChild) { $allowed-- }
    return @{ Positional = $positional; Allowed = $allowed }
}

function Test-OneFile([string]$file) {
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $nonAscii = $false
    foreach ($b in $bytes) { if ($b -ge 0x80) { $nonAscii = $true; break } }
    if ($nonAscii -and -not $hasBom) { Add-Finding $file 1 'Error' 'Encoding' '非 ASCII 文字があるのに BOM がありません。UTF-8（BOM 付き）で保存してください' }
    $raw = [System.Text.Encoding]::ASCII.GetString($bytes)
    $crlf = [regex]::Matches($raw, "`r`n").Count
    $lf = [regex]::Matches($raw, "`n").Count - $crlf
    if ($crlf -gt 0 -and $lf -gt 0) { Add-Finding $file 1 'Warn' 'LineEnding' ('改行コードが混在しています（CRLF ' + $crlf + ' / LF ' + $lf + '）') }

    $text = $null
    if ($hasBom) { $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) }
    else { $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes) }

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    foreach ($e in $errors) { Add-Finding $file $e.Extent.StartLineNumber 'Error' 'Syntax' $e.Message }

    Test-TokenList $file $tokens

    $cmds = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($c in $cmds) {
        $name = $c.GetCommandName()
        if (-not $name) { continue }
        $line = $c.Extent.StartLineNumber
        $pn = Get-ParamNames $c
        foreach ($r in $script:ParamRules) {
            if ($name -ieq $r[0] -and (Test-ParamMatch $pn $r[1])) { Add-Finding $file $line $r[2] 'Ps7Parameter' $r[3] }
        }
        if ($script:Ps7Commands.ContainsKey($name)) { Add-Finding $file $line 'Error' 'Ps7Command' $script:Ps7Commands[$name] }
        if ($name -ieq 'Join-Path') {
            $jp = Get-JoinPathArgAnalysis $c
            if ($jp.Positional -gt $jp.Allowed) { Add-Finding $file $line 'Error' 'JoinPath' 'Join-Path に子パスを 2 つ以上渡す書き方は PS7 専用です' }
        }
        $enc = Get-ParamValueText $c 'Encoding'
        if ($null -ne $enc) {
            $v = $enc.Trim("'", '"')
            if ($v -match '^(utf8BOM|utf8NoBOM|ansi)$') { Add-Finding $file $line 'Error' 'Encoding' ('-Encoding ' + $v + ' は PS7 専用です') }
            elseif ($v -ieq 'UTF8' -and ($name -match '^(Out-File|Set-Content|Add-Content|Export-Csv)$')) {
                Add-Finding $file $line 'Warn' 'EncodingBom' ($name + ' -Encoding UTF8 は 5.1 では BOM 付き、PS7 では BOM なしになります。出力の文字コードを決めているなら [System.IO.File]::WriteAllText と UTF8Encoding を使ってください')
            }
        }
        if ($name -ieq 'ConvertTo-Json' -and -not (Test-ParamMatch $pn 'Depth')) { Add-Finding $file $line 'Warn' 'JsonDepth' 'ConvertTo-Json に -Depth がありません（既定 2 で深い階層が文字列化されます）' }
        if ($name -match '^(Invoke-WebRequest|iwr)$' -and -not (Test-ParamMatch $pn 'UseBasicParsing')) {
            Add-Finding $file $line 'Warn' 'BasicParsing' 'Invoke-WebRequest に -UseBasicParsing を付けてください（5.1 では IE エンジンに依存します）'
        }
    }

    $vars = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)
    foreach ($v in $vars) {
        $vn = $v.VariablePath.UserPath
        if ($script:Ps7Vars -contains $vn) { Add-Finding $file $v.Extent.StartLineNumber 'Error' 'Ps7Variable' ('$' + $vn + ' は 5.1 にありません（Set-StrictMode 下ではエラー）') }
    }

    $members = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
    foreach ($m in $members) {
        $mn = ''
        if ($m.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $mn = $m.Member.Value }
        $margs = @()
        if ($null -ne $m.Arguments) { $margs = @($m.Arguments) }
        $line = $m.Extent.StartLineNumber
        if ($mn -ieq 'Split' -and $margs.Count -ge 1 -and $margs[0] -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $margs[0].Value.Length -gt 1) {
            Add-Finding $file $line 'Warn' 'NetFxSplit' (".Split('" + $margs[0].Value + "') は .NET Framework では「文字のどれか」で分割されます。-split（正規表現）か [string[]] と StringSplitOptions を使ってください")
        }
        if ($mn -match '^(Contains|Replace|StartsWith|EndsWith|IndexOf)$' -and -not $m.Static) {
            $isNetCoreOverload = $false
            if ($mn -ieq 'Contains' -and $margs.Count -eq 2) { $isNetCoreOverload = $true }
            if ($mn -ieq 'Replace' -and $margs.Count -eq 3) { $isNetCoreOverload = $true }
            if ($isNetCoreOverload) { Add-Finding $file $line 'Warn' 'NetFxOverload' ('.' + $mn + '() のこの引数の数のオーバーロードは .NET Framework 4.x にありません') }
        }
    }
}

$files = Get-TargetFiles $Path
foreach ($f in $files) { Test-OneFile $f }

$shown = @($script:Findings | Sort-Object File, Line)
if ($ErrorOnly) { $shown = @($shown | Where-Object { $_.Level -eq 'Error' }) }
foreach ($x in $shown) {
    $color = 'Yellow'
    if ($x.Level -eq 'Error') { $color = 'Red' }
    Write-Host ('{0}:{1} [{2}] {3}: {4}' -f $x.File, $x.Line, $x.Level, $x.Rule, $x.Message) -ForegroundColor $color
}
$nErr = @($script:Findings | Where-Object { $_.Level -eq 'Error' }).Count
$nWarn = @($script:Findings | Where-Object { $_.Level -eq 'Warn' }).Count
Write-Host ('[INFO] 対象 ' + $files.Count + ' ファイル / Error ' + $nErr + ' 件 / Warn ' + $nWarn + ' 件（実行: PowerShell ' + $PSVersionTable.PSVersion.ToString() + '）')
if ($nErr -gt 0) { exit 1 }
exit 0
