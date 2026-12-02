<#
.SYNOPSIS
    Test-Ps51Compat.ps1 の Join-Path 検査（スイッチの別名・1 文字の省略形、名前付き Path / ChildPath）を確認します。

.DESCRIPTION
    Windows PowerShell 5.1 でも PowerShell 7 でも実行できます。Pester は使いません。
    各ケースを 1 行ずつ書いた一時ファイルを Test-Ps51Compat.ps1 に渡し、JoinPath の指摘の有無を調べます。
    終了コード: すべて成功なら 0、失敗があれば 1。
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
$checker = Join-Path (Join-Path $here '..') (Join-Path 'tools' 'Test-Ps51Compat.ps1')
$checker = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($checker)
if (-not [System.IO.File]::Exists($checker)) { throw ('Test-Ps51Compat.ps1 が見つかりません: ' + $checker) }

$exe = (Get-Process -Id $PID).Path

# ExpectFlag = $true なら JoinPath の Error が出ること、そうでなければ出ないこと
$cases = @(
    @{ Name = '位置引数 3 つ'; Code = 'Join-Path a b c'; ExpectFlag = $true },
    @{ Name = '位置引数 2 つ'; Code = 'Join-Path a b'; ExpectFlag = $false },
    @{ Name = '位置引数 1 つ'; Code = 'Join-Path a'; ExpectFlag = $false },
    @{ Name = 'スイッチ別名 -vb と位置引数 3 つ'; Code = 'Join-Path -vb a b c'; ExpectFlag = $true },
    @{ Name = 'スイッチ別名 -db と位置引数 3 つ'; Code = 'Join-Path -db a b c'; ExpectFlag = $true },
    @{ Name = 'Resolve の 1 文字省略 -r と位置引数 3 つ'; Code = 'Join-Path -r a b c'; ExpectFlag = $true },
    @{ Name = 'Verbose の 1 文字省略 -v と位置引数 3 つ'; Code = 'Join-Path -v a b c'; ExpectFlag = $true },
    @{ Name = 'Debug の 1 文字省略 -D と位置引数 3 つ'; Code = 'Join-Path -D a b c'; ExpectFlag = $true },
    @{ Name = '-Resolve と位置引数 3 つ'; Code = 'Join-Path -Resolve a b c'; ExpectFlag = $true },
    @{ Name = '位置引数 3 つのあと -Verbose'; Code = 'Join-Path a b c -Verbose'; ExpectFlag = $true },
    @{ Name = '位置引数 3 つのあと -r'; Code = 'Join-Path a b c -r'; ExpectFlag = $true },
    @{ Name = '-vb と位置引数 2 つ（許容内）'; Code = 'Join-Path -vb a b'; ExpectFlag = $false },
    @{ Name = '-r と位置引数 2 つ（許容内）'; Code = 'Join-Path -r a b'; ExpectFlag = $false },
    @{ Name = '位置引数 2 つのあと -Resolve'; Code = 'Join-Path a b -Resolve'; ExpectFlag = $false },
    @{ Name = '-Resolve と位置引数 2 つ'; Code = 'Join-Path -Resolve a b'; ExpectFlag = $false },
    @{ Name = '共通パラメータ別名 -ea（値付き）と位置引数 3 つ'; Code = 'Join-Path -ea Stop a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -ev と位置引数 3 つ'; Code = 'Join-Path -ev ev a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -ov と位置引数 3 つ'; Code = 'Join-Path -ov ov a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -ob と位置引数 3 つ'; Code = 'Join-Path -ob 1 a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -wa と位置引数 3 つ'; Code = 'Join-Path -wa Continue a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -wv と位置引数 3 つ'; Code = 'Join-Path -wv wv a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -iv と位置引数 3 つ'; Code = 'Join-Path -iv iv a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -ia と位置引数 3 つ'; Code = 'Join-Path -ia Continue a b c'; ExpectFlag = $true },
    @{ Name = '共通パラメータ別名 -pv と位置引数 3 つ'; Code = 'Join-Path -pv pv a b c'; ExpectFlag = $true },
    @{ Name = '-ea と位置引数 2 つ（許容内）'; Code = 'Join-Path -ea Stop a b'; ExpectFlag = $false },
    @{ Name = 'Credential の接頭辞 -Cred と位置引数 3 つ'; Code = 'Join-Path -Cred x a b c'; ExpectFlag = $true },
    @{ Name = 'Credential の接頭辞 -Cred と位置引数 2 つ（許容内）'; Code = 'Join-Path -Cred x a b'; ExpectFlag = $false },
    @{ Name = '-UseTransaction と位置引数 3 つ'; Code = 'Join-Path -UseTransaction a b c'; ExpectFlag = $true },
    @{ Name = 'UseTransaction の別名 -usetx と位置引数 3 つ'; Code = 'Join-Path -usetx a b c'; ExpectFlag = $true },
    @{ Name = 'UseTransaction の 1 文字省略 -U と位置引数 3 つ'; Code = 'Join-Path -U a b c'; ExpectFlag = $true },
    @{ Name = '-UseTransaction と位置引数 2 つ（許容内）'; Code = 'Join-Path -UseTransaction a b'; ExpectFlag = $false },
    @{ Name = '名前付き -Path と余分な位置引数 2 つ'; Code = 'Join-Path -Path a b c'; ExpectFlag = $true },
    @{ Name = '名前付き -Path と -ChildPath と余分な位置引数'; Code = 'Join-Path -Path a -ChildPath b c'; ExpectFlag = $true },
    @{ Name = '名前付き -Path と -ChildPath だけ（許容内）'; Code = 'Join-Path -Path a -ChildPath b'; ExpectFlag = $false },
    @{ Name = '名前付き -ChildPath と位置引数 1 つ（許容内）'; Code = 'Join-Path -ChildPath b a'; ExpectFlag = $false },
    @{ Name = '名前付き -ChildPath と位置引数 2 つ'; Code = 'Join-Path -ChildPath b a c'; ExpectFlag = $true },
    @{ Name = '名前付き -Path と位置引数 1 つ（許容内）'; Code = 'Join-Path -Path a b'; ExpectFlag = $false },
    @{ Name = 'Path の接頭辞 -Pa と余分な位置引数 2 つ'; Code = 'Join-Path -Pa a b c'; ExpectFlag = $true },
    @{ Name = 'ChildPath の接頭辞 -Chi と位置引数 2 つ'; Code = 'Join-Path -Chi b a c'; ExpectFlag = $true },
    @{ Name = 'Path の別名 -PSPath と余分な位置引数 2 つ'; Code = 'Join-Path -PSPath a b c'; ExpectFlag = $true },
    @{ Name = 'PSPath の接頭辞 -PS と余分な位置引数 2 つ'; Code = 'Join-Path -PS a b c'; ExpectFlag = $true },
    @{ Name = '接頭辞 -Pa と -Chi（許容内）'; Code = 'Join-Path -Pa a -Chi b'; ExpectFlag = $false },
    @{ Name = '別名 -PSPath と -ChildPath（許容内）'; Code = 'Join-Path -PSPath a -ChildPath b'; ExpectFlag = $false },
    @{ Name = 'コロン付きの名前付き指定（許容内）'; Code = 'Join-Path -Path:a -ChildPath:b'; ExpectFlag = $false },
    @{ Name = 'スイッチに明示値 -Resolve:$true と位置引数 2 つ（許容内）'; Code = 'Join-Path -Resolve:$true a b'; ExpectFlag = $false },
    @{ Name = 'スイッチに明示値 -Resolve:$true と位置引数 3 つ'; Code = 'Join-Path -Resolve:$true a b c'; ExpectFlag = $true }
)

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('# UTF-8 BOM fixture generated by Test-Ps51Compat.JoinPath.ps1')
foreach ($c in $cases) { $lines.Add($c.Code) }
$text = [string]::Join("`n", $lines.ToArray()) + "`n"

$work = Join-Path ([System.IO.Path]::GetTempPath()) ('ps51-joinpath-' + $PID)
if ([System.IO.Directory]::Exists($work)) { [System.IO.Directory]::Delete($work, $true) }
[void][System.IO.Directory]::CreateDirectory($work)
$fixture = Join-Path $work 'cases.ps1'
$enc = New-Object System.Text.UTF8Encoding($true)
[System.IO.File]::WriteAllText($fixture, $text, $enc)

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $exe
$psi.Arguments = '-NoProfile -File "' + $checker + '" -Path "' + $fixture + '"'
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.CreateNoWindow = $true
$proc = [System.Diagnostics.Process]::Start($psi)
$stdout = $proc.StandardOutput.ReadToEnd()
$stderr = $proc.StandardError.ReadToEnd()
$proc.WaitForExit()

# "cases.ps1:<行> [Error] JoinPath: ..." の行番号（フィクスチャは 1 行目がコメント、ケースは 2 行目から）
$flagged = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($line in ($stdout + "`n" + $stderr).Replace("`r`n", "`n").Split([char]10)) {
    if ($line -cmatch 'cases\.ps1:(\d+)\s+\[Error\]\s+JoinPath:') {
        [void]$flagged.Add([int]$Matches[1])
    }
}

$pass = 0
$fail = 0
$i = 0
foreach ($c in $cases) {
    $lineNo = $i + 2
    $got = $flagged.Contains($lineNo)
    $ok = ($got -eq [bool]$c.ExpectFlag)
    if ($ok) {
        Write-Host ('[PASS] ' + $c.Name)
        $pass++
    } else {
        $want = '指摘なし'
        if ($c.ExpectFlag) { $want = 'JoinPath の指摘あり' }
        $actual = '指摘なし'
        if ($got) { $actual = 'JoinPath の指摘あり' }
        Write-Host ('[FAIL] ' + $c.Name + '  （期待: ' + $want + ' / 実際: ' + $actual + '）') -ForegroundColor Red
        Write-Host ('       ' + $c.Code) -ForegroundColor Red
        $fail++
    }
    $i++
}

Write-Host ''
Write-Host ('[INFO] ' + $pass + ' 件成功 / ' + $fail + ' 件失敗（ケース ' + $cases.Count + ' 件、チェッカー終了コード ' + $proc.ExitCode + '）')
if ($fail -gt 0) {
    Write-Host '----- チェッカーの標準出力 -----'
    Write-Host $stdout
    if ($stderr) { Write-Host '----- 標準エラー -----'; Write-Host $stderr }
}
try { [System.IO.Directory]::Delete($work, $true) } catch { }
if ($fail -gt 0) { exit 1 }
exit 0
