# InvCommon.ps1 - 共通関数 (ファイル読み込み・パス・ワイルドカード・行データ・メッセージ)

$script:InvToolVersion = '1.0.0'

function Read-InvTextFile {
    # BOM があればそれに従い、無ければ UTF-8 として厳密に読み、失敗したら ANSI (日本語 Windows では Shift_JIS) で読み直す
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2) }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { return [System.Text.Encoding]::BigEndianUnicode.GetString($bytes, 2, $bytes.Length - 2) }
    try {
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        return $strict.GetString($bytes)
    } catch {
        Add-InvMessage -Level '注意' -Where $Path -Text 'UTF-8 として読めなかったため、ANSI (日本語 Windows では Shift_JIS) として読みました。'
        return [System.Text.Encoding]::Default.GetString($bytes)
    }
}

function Test-InvBinaryFile {
    param([string]$Path)
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $buf = New-Object byte[] 4096
            $n = $fs.Read($buf, 0, $buf.Length)
            for ($i = 0; $i -lt $n; $i++) { if ($buf[$i] -eq 0) { return $true } }
            return $false
        } finally { $fs.Dispose() }
    } catch { return $true }
}

function ConvertTo-InvRegexFromGlob {
    # ワイルドカード (* ? [..] と、パス用の **) を正規表現にする。-PathMode では * は / をまたがない
    param([string]$Pattern, [switch]$PathMode)
    $sb = New-Object System.Text.StringBuilder('^')
    for ($i = 0; $i -lt $Pattern.Length; $i++) {
        $c = $Pattern[$i]
        if ($c -eq '*') {
            if ($PathMode -and $i + 1 -lt $Pattern.Length -and $Pattern[$i + 1] -eq '*') {
                $i++
                if ($i + 1 -lt $Pattern.Length -and $Pattern[$i + 1] -eq '/') { $i++; [void]$sb.Append('(?:.*/)?') } else { [void]$sb.Append('.*') }
            } elseif ($PathMode) { [void]$sb.Append('[^/]*') } else { [void]$sb.Append('.*') }
        } elseif ($c -eq '?') {
            if ($PathMode) { [void]$sb.Append('[^/]') } else { [void]$sb.Append('.') }
        } elseif ($c -eq '[') {
            $j = $Pattern.IndexOf(']', $i + 1)
            if ($j -gt $i) { $cls = $Pattern.Substring($i + 1, $j - $i - 1); if ($cls.StartsWith('!')) { $cls = '^' + $cls.Substring(1) }; [void]$sb.Append('[').Append($cls.Replace('\', '\\')).Append(']'); $i = $j }
            else { [void]$sb.Append('\[') }
        } else { [void]$sb.Append([regex]::Escape([string]$c)) }
    }
    [void]$sb.Append('$')
    return $sb.ToString()
}

function Test-InvLike {
    # 大文字小文字を区別しないワイルドカード一致。Patterns のどれかに一致したら $true
    param([string]$Text, $Patterns)
    if ($null -eq $Text) { return $false }
    foreach ($p in @($Patterns)) { if ($null -ne $p -and $Text -like [string]$p) { return $true } }
    return $false
}

function Get-InvFirstMatch {
    # ハッシュテーブルの配列から、Key のワイルドカードが Text に一致する最初の要素を返す
    param([string]$Text, $Rules, [string]$Key = 'Pattern')
    foreach ($r in @($Rules)) { if ($null -ne $r -and $Text -like [string]$r[$Key]) { return $r } }
    return $null
}

function Join-InvUnixPath {
    # コンテナ内のパス (/ 区切り) を結合して正規化する
    param([string]$Base, [string]$Child)
    if ([string]::IsNullOrEmpty($Child)) { $p = $Base }
    elseif ($Child.StartsWith('/')) { $p = $Child }
    else { if ([string]::IsNullOrEmpty($Base)) { $Base = '/' }; $p = $Base.TrimEnd('/') + '/' + $Child }
    return (Resolve-InvUnixPath $p)
}

function Resolve-InvUnixPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    $trail = $Path.EndsWith('/') -and $Path.Length -gt 1
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($seg in $Path.Split('/')) {
        if ($seg -eq '' -or $seg -eq '.') { continue }
        if ($seg -eq '..') { if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) }; continue }
        $parts.Add($seg)
    }
    $r = '/' + ($parts -join '/')
    if ($trail -and $r -ne '/') { $r += '/' }
    return $r
}

function Test-InvUnderPath {
    # Path が Parent 自身か、その配下なら $true (Parent にはワイルドカード可)
    param([string]$Path, [string]$Parent)
    if ([string]::IsNullOrEmpty($Path) -or [string]::IsNullOrEmpty($Parent)) { return $false }
    $p = $Path.TrimEnd('/'); $q = $Parent.TrimEnd('/')
    if ($q -eq '') { return $true }
    if ($q.IndexOfAny([char[]]'*?[') -ge 0) {
        $rx = (ConvertTo-InvRegexFromGlob $q -PathMode).TrimEnd('$') + '(?:/.*)?$'
        return [regex]::IsMatch($p, $rx)
    }
    return ($p -eq $q -or $p.StartsWith($q + '/'))
}

function Get-InvRelativePath {
    # ディスク上の絶対パスを Root からの相対パス (/ 区切り) にする
    param([string]$Root, [string]$Path)
    $r = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $p = [System.IO.Path]::GetFullPath($Path)
    if ($p.Length -gt $r.Length -and $p.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.Substring($r.Length + 1).Replace('\', '/') }
    if ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return '.' }
    return $p.Replace('\', '/')
}

function Join-InvDiskPath {
    # ディスク上のパスに / 区切りの相対パスを結合する (Windows / Linux 共通)
    param([string]$Base, [string]$Rel)
    if ([string]::IsNullOrEmpty($Rel) -or $Rel -eq '.') { return [System.IO.Path]::GetFullPath($Base) }
    $r = $Rel.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar)
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Base, $r))
}

function Get-InvTextWidth {
    # Excel の列幅の目安 (半角 = 1、全角・日本語 = 2)。複数行は最長の行
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0 }
    $max = 0
    foreach ($line in $Text.Split("`n")) {
        $w = 0
        foreach ($ch in $line.ToCharArray()) { $code = [int]$ch; if ($code -lt 0x0100 -or ($code -ge 0xFF61 -and $code -le 0xFF9F)) { $w += 1 } else { $w += 2 } }
        if ($w -gt $max) { $max = $w }
    }
    return $max
}

function Hide-InvSecret {
    # 機密らしい名前の値を伏せる
    param([string]$Name, [string]$Value, $Config)
    if ([string]::IsNullOrEmpty($Value)) { return $Value }
    if (Test-InvLike $Name $Config.SecretNamePatterns) {
        if ($Value -match '^\$\{?[A-Za-z_]') { return $Value }   # 変数参照なら値そのものではない
        return '******（値は伏せています）'
    }
    return $Value
}

function Hide-InvSecretInText {
    # コマンドライン中の --password=xxx / -p xxx / PASSWORD=xxx を伏せる
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $t = [regex]::Replace($Text, '(?i)(--?(?:password|passwd|secret|token)[=\s]+)("[^"]*"|''[^'']*''|\S+)', '$1******')
    $t = [regex]::Replace($t, '(?i)(\b[A-Z0-9_]*(?:PASSWORD|PASSWD|SECRET|TOKEN)[A-Z0-9_]*=)("[^"]*"|''[^'']*''|\S+)', '$1******')
    $t = [regex]::Replace($t, '(?i)(\badd-user\.sh\b.*?\s-p\s+)(\S+)', '$1******')
    $t = [regex]::Replace($t, '(?i)(password\s*=\s*)("[^"]*"|\S+)', '$1******')
    return $t
}

# ---------------------------------------------------------------- メッセージ (検出メッセージシート)
$script:InvMessages = New-Object System.Collections.Generic.List[object]
function Add-InvMessage {
    param([string]$Level, [string]$Where, [string]$Text)
    $script:InvMessages.Add([pscustomobject]@{ Level = $Level; Where = $Where; Text = $Text })
}
function Reset-InvMessages { $script:InvMessages.Clear() }

# ---------------------------------------------------------------- 一覧の 1 行
$script:InvRowFields = @('Service', 'Image', 'Stage', 'Category', 'Name', 'Version', 'Method', 'ContainerPath', 'State', 'Usable', 'UsableBasis', 'Evaluation', 'EvalReason', 'Evidence', 'Source', 'Note')
function New-InvRow {
    param([hashtable]$Data)
    $o = [ordered]@{}
    foreach ($f in $script:InvRowFields) { $o[$f] = '' }
    $o['Version'] = '不明'
    $o['Evidence'] = '未確認'
    # 内部用
    $o['Kind'] = ''           # base / bundle / package / file / deploy / module / script / cli / config / env / port / user / healthcheck / ...
    $o['Paths'] = New-Object System.Collections.Generic.List[string]
    $o['Refs'] = New-Object System.Collections.Generic.List[string]
    $o['RefKeys'] = New-Object System.Collections.Generic.List[string]
    $o['Exec'] = $false
    $o['ExecBasis'] = ''
    $o['Removed'] = ''
    $o['InFinal'] = $true
    $o['Missing'] = $false
    $o['Intent'] = ''         # Base / Middleware / Added / Runtime / Info
    $o['Flags'] = New-Object System.Collections.Generic.List[string]
    $o['StageRef'] = $null
    $o['Extra'] = @{}
    foreach ($k in $Data.Keys) { $o[$k] = $Data[$k] }
    if (-not [string]::IsNullOrEmpty([string]$o['ContainerPath']) -and $o['Paths'].Count -eq 0) { $o['Paths'].Add([string]$o['ContainerPath']) }
    return [pscustomobject]$o
}

function Copy-InvRow {
    param($Row, [hashtable]$Override)
    $h = @{}
    foreach ($p in $Row.PSObject.Properties) {
        $v = $p.Value
        if ($v -is [System.Collections.Generic.List[string]]) { $n = New-Object System.Collections.Generic.List[string]; foreach ($x in $v) { $n.Add($x) }; $v = $n }
        elseif ($v -is [hashtable]) { $v = $v.Clone() }
        $h[$p.Name] = $v
    }
    if ($Override) { foreach ($k in $Override.Keys) { $h[$k] = $Override[$k] } }
    return (New-InvRow $h)
}

function Format-InvSource {
    param([string]$Root, [string]$File, [int]$Line)
    if ([string]::IsNullOrEmpty($File)) { return '' }
    $rel = Get-InvRelativePath $Root $File
    if ($Line -gt 0) { return ('{0}:{1}' -f $rel, $Line) }
    return $rel
}
