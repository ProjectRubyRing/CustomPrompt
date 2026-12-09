# InvDockerfile.ps1 - Dockerfile / Containerfile の字句解析と、シェルコマンドの簡易分解

function ConvertFrom-InvDockerfile {
    # Dockerfile のテキストを命令の配列にする。各命令: Line, EndLine, Keyword, Args, Heredocs
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $lines = $Text -split "`r?`n"
    if ($lines.Length -gt 0 -and $lines[0].Length -gt 0 -and $lines[0][0] -eq [char]0xFEFF) { $lines[0] = $lines[0].Substring(1) }
    $escape = '\'
    # パーサーディレクティブ (先頭のコメント行のみ)
    foreach ($l in $lines) {
        $m = [regex]::Match($l, '^\s*#\s*([a-zA-Z]+)\s*=\s*(\S+)\s*$')
        if (-not $m.Success) { break }
        if ($m.Groups[1].Value -ieq 'escape') { $escape = $m.Groups[2].Value }
    }
    $out = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $lines.Length) {
        $line = $lines[$i]
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#')) { $i++; continue }
        $start = $i + 1
        $buf = New-Object System.Text.StringBuilder
        while ($true) {
            $cur = $lines[$i].TrimEnd()
            if ($cur.EndsWith($escape) -and -not $cur.EndsWith($escape + $escape)) {
                [void]$buf.Append($cur.Substring(0, $cur.Length - $escape.Length)).Append(' ')
                $i++
                # 継続中のコメント行・空行は読み飛ばす
                while ($i -lt $lines.Length -and ($lines[$i].Trim().StartsWith('#') -or $lines[$i].Trim().Length -eq 0)) { $i++ }
                if ($i -ge $lines.Length) { break }
                continue
            }
            [void]$buf.Append($cur)
            $i++
            break
        }
        $full = $buf.ToString().Trim()
        $m = [regex]::Match($full, '^(\S+)\s*(.*)$')
        $kw = $m.Groups[1].Value.ToUpperInvariant(); $argText = $m.Groups[2].Value
        # ヒアドキュメント (RUN <<EOF / COPY <<EOF dest)
        $heredocs = New-Object System.Collections.Generic.List[object]
        if ($kw -eq 'RUN' -or $kw -eq 'COPY' -or $kw -eq 'ADD') {
            foreach ($hm in [regex]::Matches($argText, '<<(-?)["'']?([A-Za-z_][A-Za-z0-9_]*)["'']?')) {
                $delim = $hm.Groups[2].Value; $strip = ($hm.Groups[1].Value -eq '-')
                $body = New-Object System.Collections.Generic.List[string]
                while ($i -lt $lines.Length) {
                    $bl = $lines[$i]; $i++
                    $cmp = $bl; if ($strip) { $cmp = $bl.TrimStart("`t") }
                    if ($cmp.TrimEnd() -eq $delim) { break }
                    $body.Add($bl)
                }
                $heredocs.Add([pscustomobject]@{ Name = $delim; Body = ($body -join "`n") })
            }
        }
        $out.Add([pscustomobject]@{ Line = $start; EndLine = $i; Keyword = $kw; Args = $argText; Heredocs = $heredocs; Raw = $full })
    }
    return , $out
}

function Split-InvFlags {
    # 命令の先頭にある --flag=value を取り出す。@{ Flags = @{}; Rest = '残り' }
    param([string]$Text)
    $flags = @{}
    $rest = $Text.TrimStart()
    while ($rest.StartsWith('--')) {
        $m = [regex]::Match($rest, '^--([A-Za-z0-9-]+)(?:=("[^"]*"|\S*))?\s*')
        if (-not $m.Success) { break }
        $v = $m.Groups[2].Value.Trim('"'); if (-not $m.Groups[2].Success) { $v = 'true' }
        $flags[$m.Groups[1].Value.ToLowerInvariant()] = $v
        $rest = $rest.Substring($m.Length)
    }
    return @{ Flags = $flags; Rest = $rest }
}

function ConvertFrom-InvExecForm {
    # ["a","b"] 形式なら文字列配列、そうでなければ $null
    param([string]$Text)
    $t = $Text.Trim()
    if (-not ($t.StartsWith('[') -and $t.EndsWith(']'))) { return $null }
    try { $a = ConvertFrom-Json $t; return , @($a | ForEach-Object { [string]$_ }) } catch { return $null }
}

function Expand-InvVariables {
    # $VAR / ${VAR} / ${VAR:-既定} / ${VAR-既定} / ${VAR:+値} を展開する。未定義の変数はそのまま残す
    param([string]$Text, [hashtable]$Vars)
    if ([string]::IsNullOrEmpty($Text) -or $Text.IndexOf('$') -lt 0) { return $Text }
    $rx = '\\\$|\$\{([A-Za-z_][A-Za-z0-9_]*)(?:(:?[-+])([^}]*))?\}|\$([A-Za-z_][A-Za-z0-9_]*)'
    return [regex]::Replace($Text, $rx, {
            param($m)
            if ($m.Value -eq '\$') { return '\$' }
            $name = $m.Groups[1].Value; if (-not $name) { $name = $m.Groups[4].Value }
            $has = $Vars.ContainsKey($name); $val = $null; if ($has) { $val = [string]$Vars[$name] }
            $op = $m.Groups[2].Value; $word = $m.Groups[3].Value
            if ($op -eq ':-') { if ($has -and $val -ne '') { return $val }; return $word }
            if ($op -eq '-') { if ($has) { return $val }; return $word }
            if ($op -eq ':+') { if ($has -and $val -ne '') { return $word }; return '' }
            if ($op -eq '+') { if ($has) { return $word }; return '' }
            if ($has) { return $val }
            return $m.Value
        })
}

function Split-InvShellWords {
    # シェルの単語分割 (引用符・エスケープを考慮)。演算子 && || ; | > >> < & は独立した要素にする
    param([string]$Text)
    $words = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $has = $false
    $i = 0; $n = $Text.Length
    while ($i -lt $n) {
        $c = $Text[$i]
        if ($c -eq "'") {
            $j = $Text.IndexOf("'", $i + 1); if ($j -lt 0) { $j = $n }
            [void]$sb.Append($Text.Substring($i + 1, [Math]::Max(0, $j - $i - 1))); $has = $true; $i = $j + 1; continue
        }
        if ($c -eq '"') {
            $i++
            while ($i -lt $n -and $Text[$i] -ne '"') {
                if ($Text[$i] -eq '\' -and $i + 1 -lt $n -and '"\$`'.IndexOf($Text[$i + 1]) -ge 0) { $i++ }
                [void]$sb.Append($Text[$i]); $i++
            }
            $has = $true; $i++; continue
        }
        if ($c -eq '\' -and $i + 1 -lt $n) { [void]$sb.Append($Text[$i + 1]); $has = $true; $i += 2; continue }
        if ([char]::IsWhiteSpace($c)) { if ($has) { $words.Add($sb.ToString()); [void]$sb.Clear(); $has = $false }; $i++; continue }
        $op = $null
        foreach ($o in @('&&', '||', '>>', '2>&1', '2>', ';', '|', '>', '<', '&', '(', ')')) {
            if ($i + $o.Length -le $n -and $Text.Substring($i, $o.Length) -eq $o) { $op = $o; break }
        }
        if ($null -ne $op -and -not ($op -eq '2>' -and $has) -and -not ($op -eq '2>&1' -and $has)) {
            if ($has) { $words.Add($sb.ToString()); [void]$sb.Clear(); $has = $false }
            $words.Add($op); $i += $op.Length; continue
        }
        [void]$sb.Append($c); $has = $true; $i++
    }
    if ($has) { $words.Add($sb.ToString()) }
    return , $words
}

function Split-InvShellCommands {
    # シェルスクリプトを単純コマンドの配列にする。各要素: @{ Words = 単語配列; Redirects = @(出力先); Text = 元の文字列 }
    param([string]$Script)
    $cmds = New-Object System.Collections.Generic.List[object]
    foreach ($physical in ($Script -split "`r?`n")) {
        $pl = $physical.Trim()
        if ($pl.StartsWith('#') -or $pl.Length -eq 0) { continue }
        $words = Split-InvShellWords $pl
        $cur = New-Object System.Collections.Generic.List[string]
        $redir = New-Object System.Collections.Generic.List[string]
        $k = 0
        while ($k -le $words.Count) {
            $w = $null; if ($k -lt $words.Count) { $w = $words[$k] }
            if ($null -eq $w -or @('&&', '||', ';', '|', '&', '(', ')') -contains $w) {
                if ($cur.Count -gt 0) {
                    # if / then / do などの予約語を外す
                    while ($cur.Count -gt 0 -and @('if', 'then', 'else', 'elif', 'do', 'done', 'fi', '!', '{', '}', 'while', 'until', 'exec', 'sudo', 'time', 'command', 'nohup') -contains $cur[0]) { $cur.RemoveAt(0) }
                    while ($cur.Count -gt 0 -and $cur[0] -match '^[A-Za-z_][A-Za-z0-9_]*=') { $cur.RemoveAt(0) }   # VAR=値 cmd
                    if ($cur.Count -gt 0 -and $cur[0] -eq 'env') { $cur.RemoveAt(0); while ($cur.Count -gt 0 -and ($cur[0] -match '^[A-Za-z_][A-Za-z0-9_]*=' -or $cur[0].StartsWith('-'))) { $cur.RemoveAt(0) } }
                    if ($cur.Count -gt 0) { $cmds.Add([pscustomobject]@{ Words = $cur.ToArray(); Redirects = $redir.ToArray(); Text = ($cur -join ' ') }) }
                }
                $cur = New-Object System.Collections.Generic.List[string]
                $redir = New-Object System.Collections.Generic.List[string]
                $k++; continue
            }
            if ($w -eq '>' -or $w -eq '>>' -or $w -eq '2>' -or $w -eq '<') {
                if ($k + 1 -lt $words.Count) { if ($w -ne '<' -and $w -ne '2>') { $redir.Add($words[$k + 1]) } }
                $k += 2; continue
            }
            if ($w -eq '2>&1') { $k++; continue }
            $cur.Add($w); $k++
        }
    }
    return , $cmds
}

function Get-InvCommandName {
    param([string]$Word)
    if ([string]::IsNullOrEmpty($Word)) { return '' }
    $n = $Word.Replace('\', '/')
    $idx = $n.LastIndexOf('/'); if ($idx -ge 0) { $n = $n.Substring($idx + 1) }
    return $n
}
