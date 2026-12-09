# InvBuild.ps1 - Dockerfile 1 つ分 (マルチステージ・ベースイメージの連鎖を含む) を解析し、コンテナに入るものを行データにする

# ---------------------------------------------------------------- ビルドコンテキスト
$script:InvContextCache = @{}
function Get-InvContextFiles {
    # コンテキスト配下の全ファイル (相対パス, / 区切り) と .dockerignore の結果
    param([string]$ContextDir, [string]$DockerfilePath)
    $key = $ContextDir + '|' + $DockerfilePath
    if ($script:InvContextCache.ContainsKey($key)) { return $script:InvContextCache[$key] }
    $files = New-Object System.Collections.Generic.List[string]
    $dirs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if ([System.IO.Directory]::Exists($ContextDir)) {
        $stack = New-Object System.Collections.Generic.Stack[string]
        $stack.Push($ContextDir)
        while ($stack.Count -gt 0) {
            $d = $stack.Pop()
            foreach ($f in [System.IO.Directory]::GetFiles($d)) { $files.Add((Get-InvRelativePath $ContextDir $f)) }
            foreach ($sd in [System.IO.Directory]::GetDirectories($d)) {
                $nm = [System.IO.Path]::GetFileName($sd)
                if (Test-InvLike $nm $script:Cfg.IgnoreDirectories) { continue }
                [void]$dirs.Add((Get-InvRelativePath $ContextDir $sd))
                $stack.Push($sd)
            }
        }
    }
    # .dockerignore (Dockerfile 名 + .dockerignore が優先)
    $patterns = New-Object System.Collections.Generic.List[object]
    $ignoreFile = $null
    if ($DockerfilePath) {
        $cand = $DockerfilePath + '.dockerignore'
        if ([System.IO.File]::Exists($cand)) { $ignoreFile = $cand }
    }
    if (-not $ignoreFile) { $cand = Join-InvDiskPath $ContextDir '.dockerignore'; if ([System.IO.File]::Exists($cand)) { $ignoreFile = $cand } }
    if ($ignoreFile) {
        foreach ($l in ((Read-InvTextFile $ignoreFile) -split "`r?`n")) {
            $t = $l.Trim(); if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
            $neg = $false; if ($t.StartsWith('!')) { $neg = $true; $t = $t.Substring(1).Trim() }
            $t = $t.Replace('\', '/').TrimStart('/').TrimEnd('/'); if ($t.StartsWith('./')) { $t = $t.Substring(2) }
            if ($t.Length -eq 0) { continue }
            $patterns.Add([pscustomobject]@{ Neg = $neg; Rx = (ConvertTo-InvRegexFromGlob $t -PathMode) })
        }
    }
    $res = [pscustomobject]@{ Dir = $ContextDir; Files = $files; Dirs = $dirs; Ignore = $patterns; IgnoreFile = $ignoreFile }
    $script:InvContextCache[$key] = $res
    return $res
}

function Test-InvDockerIgnored {
    param($Ctx, [string]$Rel)
    if ($Ctx.Ignore.Count -eq 0) { return $false }
    $cands = New-Object System.Collections.Generic.List[string]
    $parts = $Rel.Split('/')
    for ($i = 1; $i -le $parts.Length; $i++) { $cands.Add(($parts[0..($i - 1)] -join '/')) }
    $ignored = $false
    foreach ($p in $Ctx.Ignore) {
        foreach ($c in $cands) { if ([regex]::IsMatch($c, $p.Rx, 'IgnoreCase')) { $ignored = -not $p.Neg; break } }
    }
    return $ignored
}

function Resolve-InvCopySource {
    # COPY 元をコンテキスト内のファイルに展開する。@{ Items = @(@{Rel; Sub}); Missing = 理由 }
    param($Ctx, [string]$Src)
    $s = $Src.Replace('\', '/')
    while ($s.StartsWith('./')) { $s = $s.Substring(2) }
    $s = $s.TrimStart('/')
    $items = New-Object System.Collections.Generic.List[object]
    $isGlob = ($s.IndexOfAny([char[]]'*?[') -ge 0)
    $ignoredCount = 0
    if ($s -eq '' -or $s -eq '.') {
        foreach ($f in $Ctx.Files) { if (Test-InvDockerIgnored $Ctx $f) { $ignoredCount++; continue }; $items.Add([pscustomobject]@{ Rel = $f; Sub = $f }) }
        return [pscustomobject]@{ Items = $items; IsDir = $true; IsGlob = $false; Missing = '' }
    }
    $sTrim = $s.TrimEnd('/')
    if ($isGlob) {
        $rx = ConvertTo-InvRegexFromGlob $sTrim -PathMode
        foreach ($f in $Ctx.Files) {
            if ([regex]::IsMatch($f, $rx, 'IgnoreCase')) { if (Test-InvDockerIgnored $Ctx $f) { $ignoredCount++; continue }; $items.Add([pscustomobject]@{ Rel = $f; Sub = [System.IO.Path]::GetFileName($f) }); continue }
            # ディレクトリに一致した場合はその中身
            $parts = $f.Split('/')
            for ($i = 1; $i -lt $parts.Length; $i++) {
                $dir = ($parts[0..($i - 1)] -join '/')
                if ([regex]::IsMatch($dir, $rx, 'IgnoreCase')) {
                    if (Test-InvDockerIgnored $Ctx $f) { $ignoredCount++; break }
                    $items.Add([pscustomobject]@{ Rel = $f; Sub = ($parts[$i..($parts.Length - 1)] -join '/') }); break
                }
            }
        }
        $miss = ''
        if ($items.Count -eq 0) { if ($ignoredCount -gt 0) { $miss = '.dockerignore で除外されている' } else { $miss = 'ワイルドカードに一致するファイルが無い' } }
        return [pscustomobject]@{ Items = $items; IsDir = $false; IsGlob = $true; Missing = $miss }
    }
    foreach ($f in $Ctx.Files) {
        if ($f.Equals($sTrim, [StringComparison]::OrdinalIgnoreCase)) {
            if (Test-InvDockerIgnored $Ctx $f) { return [pscustomobject]@{ Items = $items; IsDir = $false; IsGlob = $false; Missing = '.dockerignore で除外されている' } }
            $items.Add([pscustomobject]@{ Rel = $f; Sub = [System.IO.Path]::GetFileName($f) })
            return [pscustomobject]@{ Items = $items; IsDir = $false; IsGlob = $false; Missing = '' }
        }
    }
    if ($Ctx.Dirs.Contains($sTrim)) {
        $prefix = $sTrim + '/'
        foreach ($f in $Ctx.Files) {
            if ($f.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                if (Test-InvDockerIgnored $Ctx $f) { $ignoredCount++; continue }
                $items.Add([pscustomobject]@{ Rel = $f; Sub = $f.Substring($prefix.Length) })
            }
        }
        $miss = ''; if ($items.Count -eq 0 -and $ignoredCount -gt 0) { $miss = '.dockerignore で除外されている' }
        return [pscustomobject]@{ Items = $items; IsDir = $true; IsGlob = $false; Missing = $miss }
    }
    return [pscustomobject]@{ Items = $items; IsDir = $false; IsGlob = $false; Missing = 'ビルドコンテキストに存在しない' }
}

# ---------------------------------------------------------------- ファイルの種類
function Get-InvFileKind {
    param([string]$DestPath, [string]$FileName, [string]$DiskPath)
    $n = $FileName.ToLowerInvariant()
    $d = $DestPath.ToLowerInvariant()
    if ($d -match '/deployments/[^/]+\.(war|ear|jar|rar|sar)$') { return 'deploy' }
    if ($d -match '/deployments/[^/]+\.(war|ear|jar|rar|sar)\.(dodeploy|skipdeploy|isdeploying|deployed|failed|undeployed|pending)$') { return 'deploymarker' }
    if ($d -match '/deployments/([^/]+\.(war|ear|sar))/') { return 'deployexploded' }
    if ($n -eq 'module.xml' -and $d -match '/modules/') { return 'module' }
    if ($d -match '/modules/' -and $n.EndsWith('.jar')) { return 'modulejar' }
    if ($n.EndsWith('.cli')) { return 'cli' }
    if ($n -match '^(standalone|domain|host)(-[\w.-]+)?\.xml$') { return 'serverconfig' }
    if ($n -eq 'standalone.conf' -or $n -eq 'standalone.conf.bat' -or $n -eq 'domain.conf') { return 'jvmconf' }
    if (Test-InvLike $n @($script:Cfg.MiddlewareArchives | ForEach-Object { $_.Pattern })) { return 'mwarchive' }
    if ($n.EndsWith('.rpm')) { return 'rpm' }
    if ($d -match '/ca-trust/source/anchors/' -or $d -match '/pki/' -and $n -match '\.(crt|cer|pem)$') { return 'cert' }
    if (Test-InvLike $n $script:Cfg.SecretFilePatterns) { return 'secret' }
    if ($n.EndsWith('.jar')) { return 'jar' }
    if ($n -match '\.(zip|tar|tgz|tar\.gz|tar\.xz|tar\.bz2|gz)$') { return 'archive' }
    if ($n -match '\.(sh|bash|ksh)$') { return 'script' }
    if ($n -match '\.(crt|cer)$') { return 'cert' }
    if ($n -match '\.(xml|properties|conf|cfg|ini|yaml|yml|json|toml|policy|security)$') { return 'configfile' }
    if ($DiskPath -and [System.IO.File]::Exists($DiskPath) -and -not (Test-InvBinaryFile $DiskPath)) {
        $first = ''
        try { $sr = New-Object System.IO.StreamReader($DiskPath); $first = $sr.ReadLine(); $sr.Dispose() } catch { $first = '' }
        if ($first -and $first.StartsWith('#!')) { return 'script' }
    }
    if ($d -match '^/usr/(local/)?s?bin/' -or $d -match '/bin/[^/]+$') { return 'binary' }
    return 'other'
}

$script:InvKindCategory = @{
    deploy = 'デプロイメント'; deployexploded = 'デプロイメント'; module = 'EAPモジュール'; modulejar = 'EAPモジュール'; cli = 'EAP設定(CLI)'
    serverconfig = 'EAP設定ファイル'; jvmconf = 'EAP設定ファイル'; mwarchive = 'インストーラ'; rpm = 'OSパッケージ'; cert = '証明書'; secret = '機密情報の可能性'
    jar = 'Javaライブラリ'; archive = 'アーカイブ'; script = 'スクリプト'; configfile = '設定ファイル'; binary = '実行ファイル'; other = 'ファイル'
}

# ---------------------------------------------------------------- ビルド (Dockerfile) の解析
function Invoke-InvBuildAnalysis {
    # 戻り値: @{ Rows; Final (最終ステージの状態); Stages; Instructions; Corpus }
    param(
        [Parameter(Mandatory = $true)]$Svc,            # サービス情報 (Name, ContextDir, DockerfilePath, DockerfileText, Target, BuildArgs, ...)
        [Parameter(Mandatory = $true)][hashtable]$ResolveLocalImage   # @{ Func = scriptblock(imageName) → 解析結果 or $null }
    )
    $root = $script:InvRoot
    $dfPath = $Svc.DockerfilePath
    $dfLabel = $Svc.DockerfileLabel
    $text = $Svc.DockerfileText
    $instrs = ConvertFrom-InvDockerfile $text
    $ctx = Get-InvContextFiles $Svc.ContextDir $dfPath
    $globalArgs = @{}
    $stages = New-Object System.Collections.Generic.List[object]
    $cur = $null
    $instrRows = New-Object System.Collections.Generic.List[object]
    $corpus = New-Object System.Collections.Generic.List[object]

    foreach ($ins in $instrs) {
        $src = ('{0}:{1}' -f $dfLabel, $ins.Line)
        $summary = ''
        if ($ins.Keyword -eq 'ARG' -and $null -eq $cur) {
            foreach ($a in (Split-InvArgDecl $ins.Args)) {
                $v = $a.Default; if ($Svc.BuildArgs.ContainsKey($a.Name)) { $v = $Svc.BuildArgs[$a.Name] }
                $v = Expand-InvVariables $v $globalArgs
                $globalArgs[$a.Name] = $v
                Register-InvVersionVar -Name $a.Name -Value $v -Source $src -Store $Svc.VersionHints
            }
            $instrRows.Add((New-InvInstrRow $Svc $null $ins 'グローバル ARG'))
            continue
        }
        if ($ins.Keyword -eq 'FROM') {
            $f = Split-InvFlags $ins.Args
            $m = [regex]::Match($f.Rest, '^(\S+)(?:\s+[Aa][Ss]\s+(\S+))?')
            $img = Expand-InvVariables $m.Groups[1].Value $globalArgs
            $name = $m.Groups[2].Value
            $stage = [pscustomobject]@{
                Index = $stages.Count; Name = $name; FromRaw = $m.Groups[1].Value; From = $img; Line = $ins.Line; Source = $src
                Parent = $null; ParentService = $null; External = $true; Rows = New-Object System.Collections.Generic.List[object]
                Inherited = New-Object System.Collections.Generic.List[object]
                Env = [ordered]@{}; EnvSrc = @{}; Args = @{}; User = ''; UserSrc = ''; Workdir = '/'; Entrypoint = $null; Cmd = $null; Healthcheck = $null
                Exposes = New-Object System.Collections.Generic.List[object]; Volumes = New-Object System.Collections.Generic.List[object]
                BaseInfo = $null; Platform = $f.Flags['platform']
            }
            foreach ($s in $stages) {
                if (($s.Name -and $s.Name -ieq $img) -or ([string]$s.Index -eq $img)) { $stage.Parent = $s; $stage.External = $false; break }
            }
            if ($stage.Parent) {
                Copy-InvStageState $stage.Parent $stage
                $summary = "ステージ $($stage.Parent.Name) を継承"
            } else {
                $local = & $ResolveLocalImage.Func $img
                if ($null -ne $local) {
                    $stage.External = $false
                    $stage.ParentService = $local
                    Copy-InvStageState $local.Final $stage
                    foreach ($r in $local.Rows) {
                        if (-not $r.InFinal) { continue }
                        $lbl = $r.Image; if (-not ($lbl -like '*ベース*')) { $lbl = ('{0} (ベース: サービス {1})' -f $r.Image, $local.ServiceName) }
                        $stage.Inherited.Add((Copy-InvRow $r @{ Image = $lbl; Service = $Svc.Name }))
                    }
                    $summary = "ローカルでビルドするイメージ (サービス $($local.ServiceName)) を継承"
                } else {
                    $stage.BaseInfo = Get-InvBaseImageInfo $img
                    $summary = "外部ベースイメージ: " + $stage.BaseInfo.Label
                }
            }
            $stages.Add($stage); $cur = $stage
            $instrRows.Add((New-InvInstrRow $Svc $cur $ins $summary))
            continue
        }
        if ($null -eq $cur) { Add-InvMessage '注意' $src "FROM より前の命令 $($ins.Keyword) は無視しました。"; continue }
        $vars = Get-InvStageVars $cur
        $before = $cur.Rows.Count
        switch ($ins.Keyword) {
            'ARG' {
                foreach ($a in (Split-InvArgDecl $ins.Args)) {
                    $v = $a.Default
                    if ($null -eq $v -and $globalArgs.ContainsKey($a.Name)) { $v = $globalArgs[$a.Name] }
                    if ($Svc.BuildArgs.ContainsKey($a.Name)) { $v = $Svc.BuildArgs[$a.Name] }
                    if ($null -ne $v) { $v = Expand-InvVariables $v $vars }
                    $cur.Args[$a.Name] = $v
                    Register-InvVersionVar -Name $a.Name -Value $v -Source $src -Store $Svc.VersionHints
                }
            }
            'ENV' { Invoke-InvEnvInstr $Svc $cur $ins $src $vars }
            'LABEL' {
                foreach ($kv in (Split-InvKeyValues $ins.Args)) { Register-InvVersionVar -Name $kv.Name -Value (Expand-InvVariables $kv.Value $vars) -Source $src -Store $Svc.VersionHints }
            }
            'WORKDIR' { $cur.Workdir = Join-InvUnixPath $cur.Workdir (Expand-InvVariables $ins.Args.Trim().Trim('"') $vars) }
            'USER' { $cur.User = (Expand-InvVariables $ins.Args.Trim() $vars); $cur.UserSrc = $src }
            'EXPOSE' {
                foreach ($p in (Split-InvShellWords (Expand-InvVariables $ins.Args $vars))) {
                    $pm = [regex]::Match($p, '^(\d+)(?:-(\d+))?(?:/(tcp|udp|sctp))?$', 'IgnoreCase')
                    if ($pm.Success) { $cur.Exposes.Add([pscustomobject]@{ Port = $pm.Groups[1].Value; PortTo = $pm.Groups[2].Value; Proto = $pm.Groups[3].Value; Source = $src }) }
                    else { Add-InvMessage '注意' $src "EXPOSE の値を解釈できませんでした: $p" }
                }
            }
            'HEALTHCHECK' {
                $hc = Split-InvFlags $ins.Args
                if ($hc.Rest.Trim() -ieq 'NONE') { $cur.Healthcheck = [pscustomobject]@{ Text = 'NONE'; Source = $src; Options = $hc.Flags } }
                else {
                    $body = [regex]::Replace($hc.Rest, '^\s*CMD\s+', '', 'IgnoreCase')
                    $ef = ConvertFrom-InvExecForm $body; if ($null -ne $ef) { $body = ($ef -join ' ') }
                    $cur.Healthcheck = [pscustomobject]@{ Text = (Expand-InvVariables $body $vars); Source = $src; Options = $hc.Flags }
                }
            }
            'ENTRYPOINT' { $cur.Entrypoint = (ConvertTo-InvCommandSpec $ins.Args $vars $src); $cur.Cmd = $null }
            'CMD' { $cur.Cmd = (ConvertTo-InvCommandSpec $ins.Args $vars $src) }
            'VOLUME' {
                $ef = ConvertFrom-InvExecForm $ins.Args; $vols = $ef; if ($null -eq $vols) { $vols = Split-InvShellWords $ins.Args }
                foreach ($v in $vols) { $cur.Volumes.Add([pscustomobject]@{ Path = (Expand-InvVariables $v $vars); Source = $src }) }
            }
            'COPY' { Invoke-InvCopyInstr $Svc $cur $ins $src $vars $ctx $stages $false }
            'ADD' { Invoke-InvCopyInstr $Svc $cur $ins $src $vars $ctx $stages $true }
            'RUN' {
                $script = Get-InvRunScript $ins $vars
                $corpus.Add([pscustomobject]@{ Text = $script; Where = "$src (RUN)"; Type = 'build'; Stage = $cur })
                Invoke-InvRunInstr $Svc $cur $script $src $vars
                $fl = (Split-InvFlags $ins.Args).Flags
                if ($fl.ContainsKey('mount') -and $fl['mount'] -match 'type=secret') { $summary = 'ビルド用シークレットをマウント (イメージには残らない)' }
            }
            default { }
        }
        $added = $cur.Rows.Count - $before
        if (-not $summary) { if ($added -gt 0) { $summary = ('{0} 行を一覧に出力' -f $added) } else { $summary = '' } }
        $instrRows.Add((New-InvInstrRow $Svc $cur $ins $summary))
    }
    if ($stages.Count -eq 0) { throw "FROM 命令が見つかりません: $dfLabel" }

    # 最終ステージ (compose の build.target があればそのステージ)
    $final = $stages[$stages.Count - 1]
    if ($Svc.Target) {
        $t = $null; foreach ($s in $stages) { if ($s.Name -ieq $Svc.Target) { $t = $s } }
        if ($t) { $final = $t } else { Add-InvMessage '警告' $dfLabel "build.target '$($Svc.Target)' のステージが見つかりません。最後のステージを最終イメージとして扱います。" }
    }
    $chain = New-Object System.Collections.Generic.List[object]
    $s = $final; while ($null -ne $s) { $chain.Insert(0, $s); $s = $s.Parent }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in $chain[0].Inherited) { $rows.Add($r) }
    $rootStage = $chain[0]
    if ($rootStage.BaseInfo) { foreach ($r in (New-InvBaseRows $Svc $rootStage)) { $rows.Add($r) } }
    foreach ($st in $stages) {
        $inChain = $chain.Contains($st)
        foreach ($r in $st.Rows) {
            if (-not $inChain) { $r.InFinal = $false }
            $rows.Add($r)
        }
        if (-not $inChain -and $st.BaseInfo) {
            foreach ($r in (New-InvBaseRows $Svc $st)) { $r.InFinal = $false; $rows.Add($r) }
        }
    }
    foreach ($ir in $instrRows) { if ($null -ne $ir.StageRef) { $ir.InFinal = $chain.Contains($ir.StageRef) } }
    return [pscustomobject]@{ ServiceName = $Svc.Name; Rows = $rows; Final = $final; Chain = $chain; Stages = $stages; Instructions = $instrRows; Corpus = $corpus; Svc = $Svc }
}

function New-InvInstrRow {
    param($Svc, $Stage, $Ins, [string]$Summary)
    $stName = ''
    if ($Stage) { $stName = $Stage.Name; if (-not $stName) { $stName = '#' + $Stage.Index } }
    $raw = Hide-InvSecretInText $Ins.Raw
    if ($raw.Length -gt 2000) { $raw = $raw.Substring(0, 2000) + ' …(省略)' }
    return [pscustomobject]@{ Service = $Svc.Name; Dockerfile = $Svc.DockerfileLabel; Line = $Ins.Line; Stage = $stName; Keyword = $Ins.Keyword; Text = $raw; Summary = $Summary; StageRef = $Stage; InFinal = $true }
}

function Copy-InvStageState {
    param($From, $To)
    foreach ($k in $From.Env.Keys) { $To.Env[$k] = $From.Env[$k]; $To.EnvSrc[$k] = $From.EnvSrc[$k] }
    $To.User = $From.User; $To.UserSrc = $From.UserSrc; $To.Workdir = $From.Workdir
    $To.Entrypoint = $From.Entrypoint; $To.Cmd = $From.Cmd; $To.Healthcheck = $From.Healthcheck
    foreach ($e in $From.Exposes) { $To.Exposes.Add($e) }
    foreach ($v in $From.Volumes) { $To.Volumes.Add($v) }
}

function Get-InvStageVars {
    param($Stage)
    $h = @{}
    foreach ($k in $Stage.Args.Keys) { if ($null -ne $Stage.Args[$k]) { $h[$k] = $Stage.Args[$k] } }
    foreach ($k in $Stage.Env.Keys) { $h[$k] = $Stage.Env[$k] }
    return $h
}

function Get-InvStageLabel {
    param($Svc, $Stage)
    $n = $Stage.Name; if (-not $n) { $n = '#' + $Stage.Index }
    return ('{0} / ステージ {1}' -f $Svc.Name, $n)
}

function Get-InvVisibleRows {
    # ステージから見えるすべての行 (継承元のステージ・ベースサービスを含む)
    param($Stage)
    $list = New-Object System.Collections.Generic.List[object]
    $s = $Stage
    while ($null -ne $s) {
        foreach ($r in $s.Rows) { $list.Add($r) }
        if ($null -eq $s.Parent) { foreach ($r in $s.Inherited) { $list.Add($r) } }
        $s = $s.Parent
    }
    return , $list
}

function Split-InvArgDecl {
    param([string]$Text)
    $out = @()
    foreach ($w in (Split-InvShellWords $Text)) {
        $i = $w.IndexOf('=')
        if ($i -gt 0) { $out += [pscustomobject]@{ Name = $w.Substring(0, $i); Default = $w.Substring($i + 1) } }
        else { $out += [pscustomobject]@{ Name = $w; Default = $null } }
    }
    return $out
}

function Split-InvKeyValues {
    # ENV / LABEL の "K=V K2=V2" または旧形式 "K V"
    param([string]$Text)
    $words = Split-InvShellWords $Text
    $out = @()
    if ($words.Count -eq 0) { return $out }
    if ($words[0].IndexOf('=') -lt 1) {
        $rest = $Text.Trim().Substring($Text.Trim().IndexOf($words[0]) + $words[0].Length).Trim()
        $out += [pscustomobject]@{ Name = $words[0]; Value = $rest.Trim('"') }
        return $out
    }
    foreach ($w in $words) {
        $i = $w.IndexOf('=')
        if ($i -gt 0) { $out += [pscustomobject]@{ Name = $w.Substring(0, $i); Value = $w.Substring($i + 1) } }
    }
    return $out
}

function Register-InvVersionVar {
    param([string]$Name, [string]$Value, [string]$Source, [hashtable]$Store)
    if ([string]::IsNullOrEmpty($Value)) { return }
    foreach ($r in $script:Cfg.VersionVariables) {
        if ($Name -match $r.NameRegex) { $Store[$r.Component] = [pscustomobject]@{ Value = $Value; Source = $Source; Name = $Name } }
    }
}

function ConvertTo-InvCommandSpec {
    param([string]$Text, [hashtable]$Vars, [string]$Src)
    $ef = ConvertFrom-InvExecForm $Text
    if ($null -ne $ef) { $words = @($ef | ForEach-Object { Expand-InvVariables $_ $Vars }); $form = 'exec' }
    else { $words = @('/bin/sh', '-c', (Expand-InvVariables $Text $Vars)); $form = 'shell' }
    return [pscustomobject]@{ Words = $words; Text = ($words -join ' '); Form = $form; Source = $Src }
}

function Get-InvRunScript {
    param($Ins, [hashtable]$Vars)
    $f = Split-InvFlags $Ins.Args
    $rest = $f.Rest
    $ef = ConvertFrom-InvExecForm $rest
    if ($null -ne $ef) { $rest = ($ef -join ' ') }
    if ($Ins.Heredocs.Count -gt 0) {
        $rest = [regex]::Replace($rest, '<<-?["'']?[A-Za-z_][A-Za-z0-9_]*["'']?', '')
        $bodies = @($Ins.Heredocs | ForEach-Object { $_.Body })
        $rest = ($rest.Trim() + "`n" + ($bodies -join "`n")).Trim()
    }
    return (Expand-InvVariables $rest $Vars)
}

# ---------------------------------------------------------------- ベースイメージ
function Get-InvBaseImageInfo {
    param([string]$Image)
    $img = $Image
    $digest = ''
    $at = $img.IndexOf('@'); if ($at -ge 0) { $digest = $img.Substring($at + 1); $img = $img.Substring(0, $at) }
    $tag = ''
    $lastSlash = $img.LastIndexOf('/'); $colon = $img.LastIndexOf(':')
    if ($colon -gt $lastSlash) { $tag = $img.Substring($colon + 1); $img = $img.Substring(0, $colon) }
    $rule = Get-InvFirstMatch $Image $script:Cfg.BaseImages
    $label = $Image
    if ($rule) { $label = '{0} ({1})' -f $rule.Name, $Image }
    return [pscustomobject]@{ Image = $Image; Repo = $img; Tag = $tag; Digest = $digest; Rule = $rule; Label = $label; Unresolved = ($Image.IndexOf('$') -ge 0) }
}

function New-InvBaseRows {
    param($Svc, $Stage)
    $bi = $Stage.BaseInfo
    $out = New-Object System.Collections.Generic.List[object]
    $lbl = Get-InvStageLabel $Svc $Stage
    $ver = '不明'
    if ($bi.Tag) { $ver = 'タグ ' + $bi.Tag }
    if ($bi.Digest) { $ver += ' / ' + $bi.Digest }
    $note = ''
    if (-not $bi.Tag -and -not $bi.Digest) { $note = 'タグ指定なし (latest)。ビルドのたびに中身が変わる可能性があります。' }
    if ($bi.Unresolved) { $note = ($note + ' イメージ名の変数を解決できませんでした。').Trim() }
    $intent = 'Base'; if (-not $bi.Rule) { $intent = 'UnknownBase' }
    $out.Add((New-InvRow @{ Service = $Svc.Name; Image = $lbl; Stage = $Stage.Name; Category = 'ベースイメージ'; Name = $bi.Image; Version = $ver; Method = 'FROM'
                ContainerPath = '/'; Source = $Stage.Source; Kind = 'base'; Intent = $intent; Note = $note; StageRef = $Stage; Extra = @{ Vendor = $(if ($bi.Rule) { $bi.Rule.Vendor } else { '' }) } }))
    if ($bi.Rule) {
        foreach ($b in $bi.Rule.Bundles) {
            $v = '不明'
            if ($b.ContainsKey('Version') -and $b.Version) { $v = $b.Version }
            if ($b.ContainsKey('VersionFromTag') -and $b.VersionFromTag -and $bi.Tag -match '^(\d+\.\d+)') { $v = $Matches[1] + ' (タグから)' }
            $vs = $null
            foreach ($k in $Svc.VersionHints.Keys) { if ($b.Name -like ($k + '*')) { $vs = $Svc.VersionHints[$k] } }
            if ($vs) { $v = '{0} ({1}: {2})' -f $vs.Value, $vs.Name, $vs.Source }
            $out.Add((New-InvRow @{ Service = $Svc.Name; Image = $lbl; Stage = $Stage.Name; Category = $b.Category; Name = $b.Name; Version = $v; Method = 'ベースイメージ同梱'
                        ContainerPath = ''; Source = $Stage.Source; Kind = 'bundle'; Intent = 'Base'; StageRef = $Stage; Extra = @{ BundleName = $b.Name; Vendor = $bi.Rule.Vendor } }))
        }
    }
    return , $out
}

# ---------------------------------------------------------------- ENV
function Invoke-InvEnvInstr {
    param($Svc, $Stage, $Ins, [string]$Src, [hashtable]$Vars)
    $lbl = Get-InvStageLabel $Svc $Stage
    foreach ($kv in (Split-InvKeyValues $Ins.Args)) {
        $val = Expand-InvVariables $kv.Value $Vars
        $old = $null; if ($Stage.Env.Contains($kv.Name)) { $old = $Stage.Env[$kv.Name] }
        $Stage.Env[$kv.Name] = $val; $Stage.EnvSrc[$kv.Name] = $Src
        $Vars[$kv.Name] = $val
        Register-InvVersionVar -Name $kv.Name -Value $val -Source $Src -Store $Svc.VersionHints
        # 以前の同名 ENV 行は上書き扱い
        foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Kind -eq 'env' -and $r.Name -eq $kv.Name -and -not $r.Removed) { $r.Removed = "後続の ENV で上書き ($Src)" ; $r.Extra['Overwritten'] = $true } }
        $shown = Hide-InvSecret $kv.Name $val $script:Cfg
        $r = New-InvRow @{ Service = $Svc.Name; Image = $lbl; Stage = $Stage.Name; Category = '環境変数'; Name = $kv.Name; Version = '-'; Method = 'ENV'
            ContainerPath = ''; Source = $Src; Kind = 'env'; Intent = 'Added'; StageRef = $Stage; Extra = @{ Value = $val; Shown = $shown; Previous = $old } }
        $r.Note = '値: ' + $shown
        $Stage.Rows.Add($r)
    }
}

# ---------------------------------------------------------------- COPY / ADD
function Invoke-InvCopyInstr {
    param($Svc, $Stage, $Ins, [string]$Src, [hashtable]$Vars, $Ctx, $Stages, [bool]$IsAdd)
    $f = Split-InvFlags $Ins.Args
    $rest = $f.Rest
    # ヒアドキュメント (COPY <<EOF /path) は 1 語にまとめる (シェルの < として分割しない)
    if ($Ins.Heredocs.Count -gt 0) { $rest = [regex]::Replace($rest, '<<-?\s*([''"]?)([A-Za-z_][\w-]*)\1', '__HEREDOC__$2') }
    $ef = ConvertFrom-InvExecForm $rest
    $words = $ef; if ($null -eq $words) { $words = Split-InvShellWords $rest }
    $words = @($words | ForEach-Object { Expand-InvVariables $_ $Vars })
    if ($words.Count -lt 2) { Add-InvMessage '警告' $Src "$($Ins.Keyword) の引数を解釈できませんでした。"; return }
    $method = $Ins.Keyword; if ($f.Flags.ContainsKey('from')) { $method += ' --from=' + $f.Flags['from'] }
    $destRaw = $words[$words.Count - 1]
    $dest = Join-InvUnixPath $Stage.Workdir $destRaw
    $srcs = @($words[0..($words.Count - 2)])
    $destIsDir = $destRaw.EndsWith('/') -or $srcs.Count -gt 1
    $chmodExec = $false
    if ($f.Flags.ContainsKey('chmod')) { $chmodExec = Test-InvExecMode $f.Flags['chmod'] }
    $lbl = Get-InvStageLabel $Svc $Stage
    $common = @{ Service = $Svc.Name; Image = $lbl; Stage = $Stage.Name; Method = $method; Source = $Src; StageRef = $Stage }

    # --from=ステージ / 外部イメージ
    if ($f.Flags.ContainsKey('from')) {
        $fromName = Expand-InvVariables $f.Flags['from'] $Vars
        $fromStage = $null
        foreach ($s in $Stages) { if (($s.Name -and $s.Name -ieq $fromName) -or ([string]$s.Index -eq $fromName)) { $fromStage = $s } }
        foreach ($sp in $srcs) {
            $sPath = Join-InvUnixPath '/' $sp
            $copied = 0
            if ($fromStage) {
                foreach ($r in (Get-InvVisibleRows $fromStage)) {
                    if ($r.Removed -or $r.Missing) { continue }
                    foreach ($p in @($r.Paths)) {
                        if (Test-InvUnderPath $p $sPath) {
                            $sub = $p.Substring([Math]::Min($p.Length, $sPath.TrimEnd('/').Length)).TrimStart('/')
                            if (-not $sub) { $sub = [System.IO.Path]::GetFileName($p) }
                            $np = $dest; if ($destIsDir -or $srcs.Count -gt 1 -or $sp.EndsWith('/') -or $p -ne $sPath) { $np = Join-InvUnixPath $dest $sub }
                            if ($p -eq $sPath -and -not $destIsDir) { $np = $dest }
                            $c = Copy-InvRow $r @{ Image = $lbl; Stage = $Stage.Name; StageRef = $Stage; Method = $method; Source = $Src; ContainerPath = $np; InFinal = $true; Removed = ''; Note = (('ステージ {0} の {1} からコピー。' -f $fromName, $p) + ' ' + $r.Note).Trim() }
                            $c.Paths.Clear(); $c.Paths.Add($np)
                            Set-InvRowKindByPath $c $np
                            $Stage.Rows.Add($c); $copied++
                            break
                        }
                    }
                }
            }
            if ($copied -eq 0) {
                $name = [System.IO.Path]::GetFileName($sPath.TrimEnd('/')); if (-not $name) { $name = $sPath }
                $np = $dest; if ($destIsDir) { $np = Join-InvUnixPath $dest $name }
                $r = New-InvRow ($common + @{ Name = $name; ContainerPath = $np })
                if ($fromStage) {
                    $r.Extra['BuildArtifact'] = $true
                    $r.Note = ('ステージ {0} でビルド時に生成されるもの ({1})。静的解析では中身を確認できません。' -f $fromName, $sPath)
                } else {
                    $r.Extra['FromImage'] = $fromName
                    $r.Note = ('外部イメージ {0} の {1} をコピー。' -f $fromName, $sPath)
                }
                Set-InvRowKindByPath $r $np
                Set-InvFileDetails $r $null $np
                $Stage.Rows.Add($r)
            }
        }
        if ($chmodExec) { foreach ($r in $Stage.Rows) { if ($r.Source -eq $Src) { $r.Exec = $true; $r.ExecBasis = "--chmod=$($f.Flags['chmod']) ($Src)" } } }
        return
    }

    $otherFiles = New-Object System.Collections.Generic.List[object]
    foreach ($sp in $srcs) {
        # ヒアドキュメント
        if ($sp.StartsWith('__HEREDOC__')) {
            $hn = $sp.Substring(11)
            $hd = $null; foreach ($h in $Ins.Heredocs) { if ($h.Name -eq $hn) { $hd = $h } }
            $np = $dest
            $r = New-InvRow ($common + @{ Name = [System.IO.Path]::GetFileName($np); ContainerPath = $np; Note = 'Dockerfile 内のヒアドキュメントで作成' })
            Set-InvRowKindByPath $r $np
            if ($hd) { $r.Extra['Content'] = $hd.Body }
            Set-InvFileDetails $r $null $np
            $Stage.Rows.Add($r)
            continue
        }
        # URL (ADD)
        if ($sp -match '^(https?|ftp)://') {
            $fn = [System.IO.Path]::GetFileName(([uri]$sp).AbsolutePath); if (-not $fn) { $fn = 'download' }
            $np = $dest; if ($destIsDir) { $np = Join-InvUnixPath $dest $fn }
            if (-not $IsAdd) { Add-InvMessage '警告' $Src "COPY では URL を指定できません: $sp" }
            $r = New-InvRow ($common + @{ Name = $fn; ContainerPath = $np; Note = ('ダウンロード元: ' + $sp) })
            $r.Extra['Url'] = $sp
            Set-InvRowKindByPath $r $np
            Set-InvDownloadTool $r $sp
            Set-InvFileDetails $r $null $np
            $Stage.Rows.Add($r)
            continue
        }
        $res = Resolve-InvCopySource $Ctx $sp
        if ($res.Missing) {
            $name = [System.IO.Path]::GetFileName($sp.TrimEnd('/')); if (-not $name) { $name = $sp }
            $np = $dest; if ($destIsDir -or $res.IsGlob) { $np = Join-InvUnixPath $dest $name }
            $r = New-InvRow ($common + @{ Name = $name; ContainerPath = $np; Missing = $true; Note = ('COPY 元 {0}: {1}' -f $sp, $res.Missing) })
            Set-InvRowKindByPath $r $np
            $Stage.Rows.Add($r)
            Add-InvMessage '警告' $Src ('COPY 元 {0} が見つかりません ({1})。このままではビルドが失敗します。' -f $sp, $res.Missing)
            continue
        }
        foreach ($it in $res.Items) {
            if ($res.IsDir) { $np = Join-InvUnixPath $dest $it.Sub }
            elseif ($destIsDir -or $res.IsGlob) { $np = Join-InvUnixPath $dest $it.Sub }
            else { $np = $dest }
            $disk = Join-InvDiskPath $Ctx.Dir $it.Rel
            $fname = [System.IO.Path]::GetFileName($it.Rel)
            $kind = Get-InvFileKind $np $fname $disk
            $isTar = $IsAdd -and ($fname -match '\.(tar|tgz|tar\.gz|tar\.xz|tar\.bz2|txz|tbz2)$')
            $entry = [pscustomobject]@{ Rel = $it.Rel; Disk = $disk; Dest = $np; Kind = $kind; Name = $fname; IsTar = $isTar }
            if ($kind -eq 'other' -or $kind -eq 'modulejar' -or $kind -eq 'deployexploded') { $otherFiles.Add($entry); continue }
            $r = New-InvRow ($common + @{ Name = $fname; ContainerPath = $np; Kind = $kind; Category = $script:InvKindCategory[$kind] })
            $r.Extra['Disk'] = $disk; $r.Extra['Rel'] = (Get-InvRelativePath $script:InvRoot $disk)
            if ($isTar) { $r.Extra['Extracted'] = $dest; $r.Note = 'ADD はローカルの tar アーカイブを自動で展開します。' }
            if ($chmodExec) { $r.Exec = $true; $r.ExecBasis = "--chmod=$($f.Flags['chmod']) ($Src)" }
            Set-InvFileDetails $r $disk $np
            $Stage.Rows.Add($r)
        }
    }
    # モジュールの jar・展開形式のデプロイ・その他のファイル
    $leftover = New-Object System.Collections.Generic.List[object]
    $exploded = @{}
    foreach ($e in $otherFiles) {
        if ($e.Kind -eq 'modulejar') {
            $dir = $e.Dest.Substring(0, $e.Dest.LastIndexOf('/'))
            $mod = $null
            foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Kind -eq 'module' -and $r.ContainerPath.StartsWith($dir + '/')) { $mod = $r } }
            if ($mod) { $mod.Extra['Jars'] += @($e.Dest); $mod.Paths.Add($e.Dest); continue }
            # module.xml が無いモジュール jar も 1 行で出す
            $r = New-InvRow ($common + @{ Name = $e.Name; ContainerPath = $e.Dest; Kind = 'jar'; Category = 'EAPモジュール'; Note = '同じディレクトリに module.xml が見つかりません (別の COPY で置かれている可能性)。' })
            $r.Extra['Disk'] = $e.Disk; $r.Extra['OrphanModuleJar'] = $true
            Set-InvFileDetails $r $e.Disk $e.Dest
            $Stage.Rows.Add($r); continue
        }
        if ($e.Kind -eq 'deployexploded') {
            $m = [regex]::Match($e.Dest, '^(.*/deployments/[^/]+\.(?:war|ear|sar))/', 'IgnoreCase')
            $k = $m.Groups[1].Value
            if (-not $exploded.ContainsKey($k)) { $exploded[$k] = New-Object System.Collections.Generic.List[object] }
            $exploded[$k].Add($e); continue
        }
        $leftover.Add($e)
    }
    foreach ($k in $exploded.Keys) {
        $r = New-InvRow ($common + @{ Name = ([System.IO.Path]::GetFileName($k) + ' (展開形式)'); ContainerPath = $k; Kind = 'deploy'; Category = 'デプロイメント'; Note = ('展開形式のデプロイ ({0} ファイル)。展開形式は .dodeploy マーカーが無いと自動デプロイされません。' -f $exploded[$k].Count) })
        $r.Extra['Exploded'] = $true
        Set-InvFileDetails $r $null $k
        $Stage.Rows.Add($r)
    }
    $th = [int]$script:Cfg.AggregateFileThreshold
    if ($leftover.Count -gt $th) {
        $ex = @($leftover | Select-Object -First 3 | ForEach-Object { $_.Rel }) -join ', '
        $r = New-InvRow ($common + @{ Name = ('{0} ほか {1} ファイル' -f ($srcs -join ' '), $leftover.Count); ContainerPath = $dest; Kind = 'files'; Category = 'ファイル'
                Note = ('まとめて表示しています (例: {0})。' -f $ex) })
        foreach ($e in $leftover) { $r.Paths.Add($e.Dest) }
        if ($chmodExec) { $r.Exec = $true; $r.ExecBasis = "--chmod=$($f.Flags['chmod']) ($Src)" }
        $Stage.Rows.Add($r)
    } else {
        foreach ($e in $leftover) {
            $r = New-InvRow ($common + @{ Name = $e.Name; ContainerPath = $e.Dest; Kind = $e.Kind; Category = $script:InvKindCategory[$e.Kind] })
            $r.Extra['Disk'] = $e.Disk
            if ($chmodExec) { $r.Exec = $true; $r.ExecBasis = "--chmod=$($f.Flags['chmod']) ($Src)" }
            Set-InvFileDetails $r $e.Disk $e.Dest
            $Stage.Rows.Add($r)
        }
    }
}

function Set-InvRowKindByPath {
    param($Row, [string]$Path)
    $fn = [System.IO.Path]::GetFileName($Path.TrimEnd('/'))
    $k = Get-InvFileKind $Path $fn $null
    if ($k -eq 'modulejar') { $k = 'jar' }
    if ($k -eq 'deployexploded') { $k = 'deploy' }
    if (-not $Row.Kind -or $Row.Kind -eq 'other' -or $Row.Kind -eq 'binary' -or $Row.Kind -eq 'files') {
        $Row.Kind = $k; $Row.Category = $script:InvKindCategory[$k]
    }
}

function Set-InvDownloadTool {
    param($Row, [string]$Url)
    foreach ($t in $script:Cfg.KnownTools) {
        foreach ($p in $t.UrlPatterns) {
            if ($Url.IndexOf($p, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or $Row.Name.IndexOf($p, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $Row.Extra['Tool'] = $t
                if ($t.Category -eq 'Javaエージェント') { $Row.Kind = 'jar'; $Row.Category = 'Javaエージェント' }
                elseif ($Row.Kind -in @('binary', 'other', 'files')) { $Row.Kind = 'binary'; $Row.Category = $t.Category }
                $Row.Name = '{0} ({1})' -f $t.Name, $Row.Name
                return
            }
        }
    }
}

function Set-InvFileDetails {
    # ファイルの種類ごとの詳細 (版数・内容・モジュール名) を設定する
    param($Row, [string]$Disk, [string]$Dest)
    $name = [System.IO.Path]::GetFileName($Dest.TrimEnd('/'))
    $content = $null
    if ($Row.Extra.ContainsKey('Content')) { $content = $Row.Extra['Content'] }
    elseif ($Disk -and [System.IO.File]::Exists($Disk) -and $Row.Kind -in @('script', 'cli', 'serverconfig', 'jvmconf', 'configfile', 'module', 'binary', 'other')) {
        $fi = New-Object System.IO.FileInfo($Disk)
        if ($fi.Length -le 2MB -and -not (Test-InvBinaryFile $Disk)) { $content = Read-InvTextFile $Disk }
    }
    if ($null -ne $content) { $Row.Extra['Content'] = $content }
    if ($Row.Kind -eq 'script' -and $null -ne $content) {
        $first = ($content -split "`n")[0]
        if ($first.StartsWith('#!')) { $Row.Extra['Shebang'] = $first.Trim() }
        if ($content.IndexOf("`r`n") -ge 0) { $Row.Flags.Add('CRLF') }
    }
    # Java エージェント・ツール
    if (-not $Row.Extra.ContainsKey('Tool')) {
        foreach ($t in $script:Cfg.KnownTools) {
            foreach ($p in $t.UrlPatterns) {
                if ($name.IndexOf($p, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $Row.Extra['Tool'] = $t
                    if ($t.Category -eq 'Javaエージェント' -and $name -like '*.jar') { $Row.Kind = 'jar'; $Row.Category = 'Javaエージェント' }
                    break
                }
            }
        }
    }
    # 版数 (ファイル名から)
    if ($name -like '*.jar' -or $name -like '*.war' -or $name -like '*.ear') {
        $jd = $null; foreach ($j in $script:Cfg.JdbcDrivers) { if ($name -like $j.Pattern) { $jd = $j; break } }
        if ($jd) {
            $Row.Extra['Jdbc'] = $jd
            if ($Row.Kind -eq 'jar') { $Row.Category = 'JDBCドライバ' }
            $vm = [regex]::Match($name, $jd.VersionRegex, 'IgnoreCase'); if ($vm.Success) { $Row.Version = $vm.Groups[1].Value + ' (ファイル名から)' }
        } else {
            $vm = [regex]::Match($name, '-(\d+(?:\.\d+)+(?:[.-][A-Za-z0-9]+)*)\.(jar|war|ear)$')
            if ($vm.Success) { $Row.Version = $vm.Groups[1].Value + ' (ファイル名から)' }
        }
    }
    if ($Row.Kind -eq 'mwarchive') {
        $rule = Get-InvFirstMatch $name $script:Cfg.MiddlewareArchives
        if ($rule) {
            $Row.Extra['Middleware'] = $rule
            $vm = [regex]::Match($name, $rule.VersionRegex, 'IgnoreCase'); if ($vm.Success) { $Row.Version = $vm.Groups[1].Value + ' (ファイル名から)' }
            $Row.Name = '{0} インストーラ ({1})' -f $rule.Name, $name
        }
    }
    if ($Row.Kind -eq 'module') {
        $Row.Extra['Jars'] = @()
        $Row.Extra['ModuleName'] = ''
        if ($null -ne $content) {
            try {
                $x = New-Object System.Xml.XmlDocument; $x.XmlResolver = $null; $x.LoadXml($content)
                $mn = $x.DocumentElement.GetAttribute('name')
                $Row.Extra['ModuleName'] = $mn
                $res = @(); foreach ($n in $x.SelectNodes("//*[local-name()='resource-root']")) { $res += $n.GetAttribute('path') }
                $Row.Extra['Resources'] = $res
                $deps = @(); foreach ($n in $x.SelectNodes("//*[local-name()='dependencies']/*[local-name()='module']")) { $deps += $n.GetAttribute('name') }
                $Row.Extra['Dependencies'] = $deps
                $Row.Name = 'モジュール ' + $mn
            } catch { Add-InvMessage '警告' $Row.Source ('module.xml を解析できませんでした: {0}' -f $_.Exception.Message) }
        } else {
            $m = [regex]::Match($Dest, '/modules/(?:system/layers/[^/]+/)?(.+)/([^/]+)/module\.xml$')
            if ($m.Success) { $Row.Extra['ModuleName'] = $m.Groups[1].Value.Replace('/', '.'); $Row.Name = 'モジュール ' + $Row.Extra['ModuleName'] }
        }
    }
    if ($Row.Kind -eq 'cli' -and $null -ne $content) { $Row.Extra['CliOps'] = @(ConvertFrom-InvCli $content) }
    if ($Row.Kind -eq 'serverconfig' -and $null -ne $content) { $Row.Extra['ServerConfig'] = ConvertFrom-InvServerConfig $content $Row.Source }
}

function Test-InvExecMode {
    param([string]$Mode)
    if ($Mode -match '^[0-7]{3,4}$') { $u = [int][string]$Mode[$Mode.Length - 3]; return (($u -band 1) -eq 1) }
    return ($Mode -match 'x')
}
