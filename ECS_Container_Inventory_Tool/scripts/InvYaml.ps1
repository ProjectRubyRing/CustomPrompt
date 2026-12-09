# InvYaml.ps1 - docker compose ファイルを読むための最小限の YAML パーサー (Windows PowerShell 5.1 / PowerShell 7)
# 対応: ブロック形式のマップ・シーケンス、フロー形式 [..] {..}、引用符付き文字列、ブロックスカラー (| >)、
#       アンカー (&) / エイリアス (*) / マージキー (<<)、コメント、複数ドキュメント区切り (---)。
# 非対応: タグ (!!)、複数行にまたがる引用符なしスカラー、複雑なキー (?)。
# 各ノードは @{ K = 'map'|'seq'|'scalar'; V = 値; L = 行番号 } の形で返す (行番号は定義元の表示に使う)。

function New-YNode {
    param([string]$Kind, $Value, [int]$Line)
    return [pscustomobject]@{ K = $Kind; V = $Value; L = $Line }
}

function Remove-YamlComment {
    # 引用符の外にある「行頭または空白の直後の #」以降を取り除く
    param([string]$Text)
    $inS = $false; $inD = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $c = $Text[$i]
        if ($inD) { if ($c -eq '\' ) { $i++; continue }; if ($c -eq '"') { $inD = $false }; continue }
        if ($inS) { if ($c -eq "'") { $inS = $false }; continue }
        if ($c -eq '"') { $inD = $true; continue }
        if ($c -eq "'") { $inS = $true; continue }
        if ($c -eq '#' -and ($i -eq 0 -or [char]::IsWhiteSpace($Text[$i - 1]))) { return $Text.Substring(0, $i).TrimEnd() }
    }
    return $Text.TrimEnd()
}

function ConvertFrom-YamlScalarText {
    param([string]$Text)
    $t = $Text.Trim()
    if ($t.Length -ge 2 -and $t.StartsWith('"') -and $t.EndsWith('"')) {
        $s = $t.Substring(1, $t.Length - 2)
        $sb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $s.Length; $i++) {
            $c = $s[$i]
            if ($c -eq '\' -and $i + 1 -lt $s.Length) {
                $i++; $n = $s[$i]
                switch ($n) { 'n' { [void]$sb.Append("`n") } 't' { [void]$sb.Append("`t") } '"' { [void]$sb.Append('"') } '\' { [void]$sb.Append('\') } default { [void]$sb.Append('\').Append($n) } }
            } else { [void]$sb.Append($c) }
        }
        return $sb.ToString()
    }
    if ($t.Length -ge 2 -and $t.StartsWith("'") -and $t.EndsWith("'")) { return $t.Substring(1, $t.Length - 2).Replace("''", "'") }
    if ($t -eq '~' -or $t -eq 'null' -or $t -eq 'Null' -or $t -eq 'NULL') { return $null }
    return $t
}

function Split-YamlKey {
    # "key: value" / "key:" なら @(key, rest) を返す。キーでなければ $null
    param([string]$Text)
    $m = [regex]::Match($Text, '^(?<k>"(?:[^"\\]|\\.)*"|''(?:[^'']|'''')*''|[^\s''"\[\]{},#&*!|>%@`-][^:]*?|-[^\s:][^:]*?)\s*:(?:\s+(?<v>.*)|$)')
    if (-not $m.Success) { return $null }
    return @((ConvertFrom-YamlScalarText $m.Groups['k'].Value), $m.Groups['v'].Value)
}

function ConvertFrom-YamlFlow {
    # フロー形式 ([a, b] / {k: v}) の文字列を解析する
    param([string]$Text, [int]$Line, [hashtable]$Anchors)
    $state = @{ S = $Text; P = 0 }
    $node = Read-YamlFlowValue $state $Line $Anchors
    return $node
}

function Read-YamlFlowValue {
    param($St, [int]$Line, [hashtable]$Anchors)
    $s = $St.S
    while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
    if ($St.P -ge $s.Length) { return (New-YNode 'scalar' $null $Line) }
    $c = $s[$St.P]
    if ($c -eq '[') {
        $St.P++; $list = New-Object System.Collections.ArrayList
        while ($true) {
            while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
            if ($St.P -ge $s.Length) { throw "フロー形式のシーケンスが閉じていません (行 $Line)" }
            if ($s[$St.P] -eq ']') { $St.P++; break }
            [void]$list.Add((Read-YamlFlowValue $St $Line $Anchors))
            while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
            if ($St.P -lt $s.Length -and $s[$St.P] -eq ',') { $St.P++ }
        }
        return (New-YNode 'seq' $list $Line)
    }
    if ($c -eq '{') {
        $St.P++; $map = New-Object System.Collections.Specialized.OrderedDictionary
        while ($true) {
            while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
            if ($St.P -ge $s.Length) { throw "フロー形式のマップが閉じていません (行 $Line)" }
            if ($s[$St.P] -eq '}') { $St.P++; break }
            $kNode = Read-YamlFlowScalar $St $Line $true
            while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
            $v = New-YNode 'scalar' $null $Line
            if ($St.P -lt $s.Length -and $s[$St.P] -eq ':') { $St.P++; $v = Read-YamlFlowValue $St $Line $Anchors }
            $map[[string]$kNode.V] = $v
            while ($St.P -lt $s.Length -and [char]::IsWhiteSpace($s[$St.P])) { $St.P++ }
            if ($St.P -lt $s.Length -and $s[$St.P] -eq ',') { $St.P++ }
        }
        return (New-YNode 'map' $map $Line)
    }
    if ($c -eq '*') {
        $St.P++; $start = $St.P
        while ($St.P -lt $s.Length -and ',]} '.IndexOf($s[$St.P]) -lt 0) { $St.P++ }
        $name = $s.Substring($start, $St.P - $start)
        if ($Anchors.ContainsKey($name)) { return $Anchors[$name] }
        throw "未定義のエイリアス *$name (行 $Line)"
    }
    return (Read-YamlFlowScalar $St $Line $false)
}

function Read-YamlFlowScalar {
    param($St, [int]$Line, [bool]$IsKey)
    $s = $St.S; $start = $St.P
    if ($s[$St.P] -eq '"' -or $s[$St.P] -eq "'") {
        $q = $s[$St.P]; $St.P++
        while ($St.P -lt $s.Length) {
            if ($q -eq '"' -and $s[$St.P] -eq '\') { $St.P += 2; continue }
            if ($s[$St.P] -eq $q) {
                if ($q -eq "'" -and $St.P + 1 -lt $s.Length -and $s[$St.P + 1] -eq "'") { $St.P += 2; continue }
                $St.P++; break
            }
            $St.P++
        }
        return (New-YNode 'scalar' (ConvertFrom-YamlScalarText $s.Substring($start, $St.P - $start)) $Line)
    }
    while ($St.P -lt $s.Length) {
        $ch = $s[$St.P]
        if (',]}'.IndexOf($ch) -ge 0) { break }
        if ($ch -eq ':' -and ($St.P + 1 -ge $s.Length -or ' ,]}'.IndexOf($s[$St.P + 1]) -ge 0)) { break }
        $St.P++
    }
    return (New-YNode 'scalar' (ConvertFrom-YamlScalarText $s.Substring($start, $St.P - $start)) $Line)
}

function ConvertFrom-InvYaml {
    # YAML テキストを解析し、最初のドキュメントのルートノードを返す
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $raw = $Text -split "`r?`n"
    $lines = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $raw.Length; $i++) {
        $r = $raw[$i].Replace("`t", '    ')
        if ($i -eq 0 -and $r.Length -gt 0 -and $r[0] -eq [char]0xFEFF) { $r = $r.Substring(1) }
        [void]$lines.Add([pscustomobject]@{ No = $i + 1; Raw = $r })
    }
    $ctx = @{ Lines = $lines; Pos = 0; Anchors = @{} }
    Skip-YamlBlank $ctx
    if ($ctx.Pos -lt $lines.Count -and $lines[$ctx.Pos].Raw.Trim() -eq '---') { $ctx.Pos++; Skip-YamlBlank $ctx }
    if ($ctx.Pos -ge $lines.Count) { return (New-YNode 'map' (New-Object System.Collections.Specialized.OrderedDictionary) 1) }
    $first = Get-YamlLine $ctx
    return (Read-YamlBlock $ctx $first.Indent)
}

function Skip-YamlBlank {
    param($Ctx)
    while ($Ctx.Pos -lt $Ctx.Lines.Count) {
        $t = Remove-YamlComment $Ctx.Lines[$Ctx.Pos].Raw
        if ($t.Trim().Length -gt 0 -and $t.Trim() -ne '---') { return }
        if ($t.Trim() -eq '---' -and $Ctx.Pos -gt 0) { $Ctx.Pos = $Ctx.Lines.Count; return } # 2 つ目以降のドキュメントは読まない
        $Ctx.Pos++
    }
}

function Get-YamlLine {
    param($Ctx)
    $l = $Ctx.Lines[$Ctx.Pos]
    if ($null -ne $l.PSObject.Properties['Override'] -and $null -ne $l.Override) { return $l.Override }
    $t = Remove-YamlComment $l.Raw
    $ind = $t.Length - $t.TrimStart().Length
    return [pscustomobject]@{ Indent = $ind; Text = $t.Trim(); No = $l.No }
}

function Set-YamlLineOverride {
    param($Ctx, [int]$Indent, [string]$Text)
    $l = $Ctx.Lines[$Ctx.Pos]
    $o = [pscustomobject]@{ Indent = $Indent; Text = $Text; No = $l.No }
    if ($null -eq $l.PSObject.Properties['Override']) { $l | Add-Member -NotePropertyName Override -NotePropertyValue $o } else { $l.Override = $o }
}

function Clear-YamlLineOverride {
    param($Ctx, [int]$Pos)
    $l = $Ctx.Lines[$Pos]
    if ($null -ne $l.PSObject.Properties['Override']) { $l.Override = $null }
}

function Read-YamlBlock {
    param($Ctx, [int]$Indent)
    Skip-YamlBlank $Ctx
    if ($Ctx.Pos -ge $Ctx.Lines.Count) { return (New-YNode 'scalar' $null 0) }
    $ln = Get-YamlLine $Ctx
    if ($ln.Text -eq '-' -or $ln.Text.StartsWith('- ')) { return (Read-YamlSeq $Ctx $ln.Indent) }
    if ($null -ne (Split-YamlKey $ln.Text)) { return (Read-YamlMap $Ctx $ln.Indent) }
    $Ctx.Pos++
    return (Read-YamlValueText $Ctx $ln.Text $ln.No $Indent)
}

function Read-YamlValueText {
    # キーやシーケンス要素の右側に書かれた値 (行を読み終わった後に呼ぶ)
    param($Ctx, [string]$Text, [int]$LineNo, [int]$ParentIndent)
    $t = $Text.Trim()
    $anchor = $null
    if ($t.StartsWith('&')) {
        $m = [regex]::Match($t, '^&(\S+)\s*(.*)$'); $anchor = $m.Groups[1].Value; $t = $m.Groups[2].Value.Trim()
    }
    if ($t.StartsWith('!')) { $t = ([regex]::Replace($t, '^!\S*\s*', '')) }
    $node = $null
    if ($t.Length -eq 0) {
        Skip-YamlBlank $Ctx
        if ($Ctx.Pos -lt $Ctx.Lines.Count) {
            $nx = Get-YamlLine $Ctx
            $isSeq = ($nx.Text -eq '-' -or $nx.Text.StartsWith('- '))
            if ($nx.Indent -gt $ParentIndent -or ($isSeq -and $nx.Indent -eq $ParentIndent -and $ParentIndent -ge 0)) { $node = Read-YamlBlock $Ctx $nx.Indent }
        }
        if ($null -eq $node) { $node = New-YNode 'scalar' $null $LineNo }
    } elseif ($t.StartsWith('*')) {
        $name = $t.Substring(1).Trim()
        if (-not $Ctx.Anchors.ContainsKey($name)) { throw "未定義のエイリアス *$name (行 $LineNo)" }
        $node = $Ctx.Anchors[$name]
    } elseif ($t -match '^[|>][+-]?\d*$') {
        $fold = $t.StartsWith('>'); $keep = $t.Contains('+'); $strip = $t.Contains('-')
        $buf = New-Object System.Collections.Generic.List[string]; $bi = -1
        while ($Ctx.Pos -lt $Ctx.Lines.Count) {
            $r = $Ctx.Lines[$Ctx.Pos].Raw
            if ($r.Trim().Length -eq 0) { $buf.Add(''); $Ctx.Pos++; continue }
            $ind = $r.Length - $r.TrimStart().Length
            if ($ind -le $ParentIndent) { break }
            if ($bi -lt 0) { $bi = $ind }
            if ($ind -lt $bi) { break }
            $buf.Add($r.Substring($bi)); $Ctx.Pos++
        }
        while (-not $keep -and $buf.Count -gt 0 -and $buf[$buf.Count - 1] -eq '') { $buf.RemoveAt($buf.Count - 1) }
        if ($fold) { $s = ($buf -join ' ') } else { $s = ($buf -join "`n") }
        if (-not $strip -and -not $fold) { $s += "`n" }
        $node = New-YNode 'scalar' $s $LineNo
    } elseif ($t.StartsWith('[') -or $t.StartsWith('{')) {
        # 括弧が閉じるまで次の行を連結する
        $acc = $t
        while ((Test-YamlFlowOpen $acc) -and $Ctx.Pos -lt $Ctx.Lines.Count) { $acc += ' ' + (Remove-YamlComment $Ctx.Lines[$Ctx.Pos].Raw).Trim(); $Ctx.Pos++ }
        $node = ConvertFrom-YamlFlow $acc $LineNo $Ctx.Anchors
    } else {
        $node = New-YNode 'scalar' (ConvertFrom-YamlScalarText $t) $LineNo
    }
    if ($anchor) { $Ctx.Anchors[$anchor] = $node }
    return $node
}

function Test-YamlFlowOpen {
    param([string]$Text)
    $depth = 0; $inS = $false; $inD = $false
    foreach ($c in $Text.ToCharArray()) {
        if ($inD) { if ($c -eq '"') { $inD = $false }; continue }
        if ($inS) { if ($c -eq "'") { $inS = $false }; continue }
        if ($c -eq '"') { $inD = $true } elseif ($c -eq "'") { $inS = $true }
        elseif ($c -eq '[' -or $c -eq '{') { $depth++ } elseif ($c -eq ']' -or $c -eq '}') { $depth-- }
    }
    return ($depth -gt 0)
}

function Read-YamlMap {
    param($Ctx, [int]$Indent)
    $map = New-Object System.Collections.Specialized.OrderedDictionary
    $merges = New-Object System.Collections.ArrayList
    $startLine = (Get-YamlLine $Ctx).No
    while ($true) {
        Skip-YamlBlank $Ctx
        if ($Ctx.Pos -ge $Ctx.Lines.Count) { break }
        $ln = Get-YamlLine $Ctx
        if ($ln.Indent -ne $Indent) { if ($ln.Indent -gt $Indent) { throw "インデントが不正です (行 $($ln.No))" }; break }
        $kv = Split-YamlKey $ln.Text
        if ($null -eq $kv) { break }
        $pos = $Ctx.Pos; $Ctx.Pos++
        Clear-YamlLineOverride $Ctx $pos
        $val = Read-YamlValueText $Ctx $kv[1] $ln.No $Indent
        if ($kv[0] -eq '<<') { [void]$merges.Add($val); continue }
        $map[[string]$kv[0]] = [pscustomobject]@{ K = $val.K; V = $val.V; L = $val.L; KeyLine = $ln.No }
    }
    foreach ($m in $merges) {
        $srcs = @($m); if ($m.K -eq 'seq') { $srcs = @($m.V) }
        foreach ($src in $srcs) {
            if ($src.K -ne 'map') { continue }
            foreach ($k in $src.V.Keys) { if (-not $map.Contains($k)) { $map[$k] = $src.V[$k] } }
        }
    }
    return (New-YNode 'map' $map $startLine)
}

function Read-YamlSeq {
    param($Ctx, [int]$Indent)
    $list = New-Object System.Collections.ArrayList
    $startLine = (Get-YamlLine $Ctx).No
    while ($true) {
        Skip-YamlBlank $Ctx
        if ($Ctx.Pos -ge $Ctx.Lines.Count) { break }
        $ln = Get-YamlLine $Ctx
        if ($ln.Indent -ne $Indent -or -not ($ln.Text -eq '-' -or $ln.Text.StartsWith('- '))) { break }
        $content = ''
        if ($ln.Text.Length -gt 1) { $content = $ln.Text.Substring(2) }
        $lead = $ln.Text.Length - 2 - $content.TrimStart().Length
        $content = $content.Trim()
        $kv = $null; if ($content.Length -gt 0) { $kv = Split-YamlKey $content }
        if ($null -ne $kv -and -not $content.StartsWith('{') -and -not $content.StartsWith('[')) {
            # "- key: value" はインデントを要素の位置にずらしたマップとして読む
            $newIndent = $Indent + 2 + [Math]::Max(0, $lead)
            Set-YamlLineOverride $Ctx $newIndent $content
            [void]$list.Add((Read-YamlMap $Ctx $newIndent))
        } elseif ($content.Length -gt 0 -and ($content.StartsWith('- ') -or $content -eq '-')) {
            $newIndent = $Indent + 2 + [Math]::Max(0, $lead)
            Set-YamlLineOverride $Ctx $newIndent $content
            [void]$list.Add((Read-YamlSeq $Ctx $newIndent))
        } else {
            $Ctx.Pos++
            [void]$list.Add((Read-YamlValueText $Ctx $content $ln.No $Indent))
        }
    }
    return (New-YNode 'seq' $list $startLine)
}

# ---------------------------------------------------------------- アクセサ
function Get-YChild {
    param($Node, [string]$Key)
    if ($null -eq $Node -or $Node.K -ne 'map') { return $null }
    if ($Node.V.Contains($Key)) { return $Node.V[$Key] }
    return $null
}

function Get-YText {
    param($Node, [string]$Key)
    $n = $Node; if ($Key) { $n = Get-YChild $Node $Key }
    if ($null -eq $n -or $n.K -ne 'scalar' -or $null -eq $n.V) { return $null }
    return [string]$n.V
}

function Get-YLine {
    param($Node, [string]$Key)
    $n = Get-YChild $Node $Key
    if ($null -eq $n) { return 0 }
    if ($null -ne $n.PSObject.Properties['KeyLine']) { return [int]$n.KeyLine }
    return [int]$n.L
}

function Get-YList {
    # シーケンスなら要素ノードの配列、スカラーなら 1 要素の配列を返す
    param($Node)
    if ($null -eq $Node) { return @() }
    if ($Node.K -eq 'seq') { return @($Node.V) }
    if ($Node.K -eq 'scalar' -and $null -ne $Node.V) { return @($Node) }
    return @()
}

function ConvertTo-YPlain {
    # ノードを PowerShell の値 (ハッシュテーブル・配列・文字列) に変換する
    param($Node)
    if ($null -eq $Node) { return $null }
    if ($Node.K -eq 'scalar') { return $Node.V }
    if ($Node.K -eq 'seq') { $a = @(); foreach ($x in $Node.V) { $a += , (ConvertTo-YPlain $x) }; return , $a }
    $h = [ordered]@{}
    foreach ($k in $Node.V.Keys) { $h[$k] = ConvertTo-YPlain $Node.V[$k] }
    return $h
}
