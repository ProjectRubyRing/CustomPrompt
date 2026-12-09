# InvAnalysis.ps1 - ビルド一式 (compose + Dockerfile + ECS タスク定義) の解析と、利用可否・評価の判定

$script:InvCategoryOrder = @('ベースイメージ', 'OS', 'ミドルウェア', 'ミドルウェア更新', 'OSパッケージ更新', 'OSパッケージ削除', 'OSパッケージ', 'OSパッケージグループ', 'OSパッケージ (モジュール)',
    'OSパッケージ（依存関係で追加）', 'OSパッケージ（ベース同梱）', 'OSパッケージ（実機）', 'インストーラ', 'ツール', 'エージェント', 'Javaエージェント', 'JDBCドライバ', 'EAPモジュール',
    'Javaライブラリ', 'Pythonパッケージ', 'Node.jsパッケージ', 'ソフトウェア (アーカイブ展開)', 'アーカイブ', 'ダウンロードファイル', 'デプロイメント', 'EAP設定ファイル', 'EAP設定(CLI)', 'EAP設定',
    'EAP認証ユーザー', '設定変更', '設定ファイル', 'スクリプト', '実行ファイル', '証明書', '機密情報の可能性', 'ファイル', 'シンボリックリンク', 'OSユーザー', 'OSグループ',
    '環境変数', '公開ポート', '実行ユーザー', '起動コマンド', 'ヘルスチェック', 'ボリューム', 'ビルド処理', '外部イメージ', '実行時設定(compose)', 'ECSタスク定義')

# ---------------------------------------------------------------- compose
function Find-InvComposeFiles {
    param([string]$Root, [string[]]$Explicit)
    if ($Explicit -and $Explicit.Count -gt 0) {
        return , @($Explicit | ForEach-Object { if ([System.IO.Path]::IsPathRooted($_)) { [System.IO.Path]::GetFullPath($_) } else { Join-InvDiskPath $Root $_ } })
    }
    $primary = @('compose.yaml', 'compose.yml', 'docker-compose.yaml', 'docker-compose.yml')
    $override = @('compose.override.yaml', 'compose.override.yml', 'docker-compose.override.yaml', 'docker-compose.override.yml')
    $dir = $null
    foreach ($p in $primary) { if ([System.IO.File]::Exists((Join-InvDiskPath $Root $p))) { $dir = $Root; break } }
    if (-not $dir) {
        # 直下に無ければ 3 階層まで探す (一番浅いもの)
        $best = $null; $bestDepth = 99
        $queue = New-Object System.Collections.Generic.Queue[object]; $queue.Enqueue(@($Root, 0))
        while ($queue.Count -gt 0) {
            $it = $queue.Dequeue(); $d = $it[0]; $depth = $it[1]
            if ($depth -gt 3 -or $depth -ge $bestDepth) { continue }
            foreach ($p in $primary) { if ([System.IO.File]::Exists((Join-InvDiskPath $d $p))) { if ($depth -lt $bestDepth) { $best = $d; $bestDepth = $depth } } }
            foreach ($sd in [System.IO.Directory]::GetDirectories($d)) { if (-not (Test-InvLike ([System.IO.Path]::GetFileName($sd)) $script:Cfg.IgnoreDirectories)) { $queue.Enqueue(@($sd, $depth + 1)) } }
        }
        $dir = $best
        if ($dir) { Add-InvMessage '情報' (Get-InvRelativePath $Root $dir) '選択したフォルダの直下に compose ファイルが無いため、下位のフォルダの compose ファイルを使いました。' }
    }
    if (-not $dir) { return , @() }
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($p in $primary) { $f = Join-InvDiskPath $dir $p; if ([System.IO.File]::Exists($f)) { $list.Add($f); break } }
    foreach ($p in $override) { $f = Join-InvDiskPath $dir $p; if ([System.IO.File]::Exists($f)) { $list.Add($f); break } }
    foreach ($f in [System.IO.Directory]::GetFiles($dir)) {
        $n = [System.IO.Path]::GetFileName($f)
        if ($n -match '^(docker-)?compose\..+\.ya?ml$' -and -not ($list -contains $f) -and -not ($override -contains $n)) {
            Add-InvMessage '情報' (Get-InvRelativePath $Root $f) '追加の compose ファイルは既定では読みません (docker compose の既定動作と同じ)。必要なら -ComposeFile で指定してください。'
        }
    }
    return , $list.ToArray()
}

function Read-InvDotEnv {
    param([string]$Path)
    $h = @{}
    if (-not [System.IO.File]::Exists($Path)) { return $h }
    foreach ($l in ((Read-InvTextFile $Path) -split "`r?`n")) {
        $t = $l.Trim(); if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
        if ($t.StartsWith('export ')) { $t = $t.Substring(7).Trim() }
        $i = $t.IndexOf('='); if ($i -lt 1) { continue }
        $k = $t.Substring(0, $i).Trim(); $v = $t.Substring($i + 1).Trim()
        if ($v.Length -ge 2 -and (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'")))) { $v = $v.Substring(1, $v.Length - 2) }
        else { $ci = $v.IndexOf(' #'); if ($ci -ge 0) { $v = $v.Substring(0, $ci).Trim() } }
        $h[$k] = $v
    }
    return $h
}

function Expand-InvCompose {
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $t = $Text.Replace('$$', [string][char]0xE000)
    $t = [regex]::Replace($t, '\$\{([A-Za-z_][A-Za-z0-9_]*):?\?[^}]*\}', '${$1}')
    $t = Expand-InvVariables $t $script:InvComposeEnv
    return $t.Replace([string][char]0xE000, '$')
}

function Get-InvSvcNode { param($Svc, [string]$Key) if ($Svc.Keys.ContainsKey($Key)) { return $Svc.Keys[$Key].Node }; return $null }
function Get-InvSvcText { param($Svc, [string]$Key) $n = Get-InvSvcNode $Svc $Key; if ($null -eq $n -or $n.K -ne 'scalar') { return $null }; return (Expand-InvCompose ([string]$n.V)) }
function Get-InvSvcSource {
    param($Svc, [string]$Key, $Node)
    $f = $Svc.ComposeFile; if ($Svc.Keys.ContainsKey($Key)) { $f = $Svc.Keys[$Key].File }
    $line = 0; if ($Node) { $line = [int]$Node.L } elseif ($Svc.Keys.ContainsKey($Key)) { $n = $Svc.Keys[$Key].Node; $line = [int]$n.L; if ($null -ne $n.PSObject.Properties['KeyLine']) { $line = [int]$n.KeyLine } }
    return (Format-InvSource $script:InvRoot $f $line)
}

function Get-InvMapOrList {
    # environment / args / labels の「マップ」か「K=V のリスト」を [ordered] にする。値はノード行番号付き
    param($Node)
    $out = [ordered]@{}
    if ($null -eq $Node) { return $out }
    if ($Node.K -eq 'map') {
        foreach ($k in $Node.V.Keys) { $v = $Node.V[$k]; $txt = $null; if ($v.K -eq 'scalar') { $txt = $v.V }; $ln = $v.L; if ($null -ne $v.PSObject.Properties['KeyLine']) { $ln = $v.KeyLine }; $out[$k] = [pscustomobject]@{ Value = (Expand-InvCompose $txt); Line = $ln } }
    } elseif ($Node.K -eq 'seq') {
        foreach ($it in $Node.V) {
            if ($it.K -ne 'scalar' -or $null -eq $it.V) { continue }
            $s = [string]$it.V; $i = $s.IndexOf('=')
            if ($i -gt 0) { $out[$s.Substring(0, $i)] = [pscustomobject]@{ Value = (Expand-InvCompose $s.Substring($i + 1)); Line = $it.L } }
            else { $v = $null; if ($script:InvComposeEnv.ContainsKey($s)) { $v = $script:InvComposeEnv[$s] }; $out[$s] = [pscustomobject]@{ Value = $v; Line = $it.L } }
        }
    }
    return $out
}

function Read-InvComposeServices {
    param([string[]]$Files)
    $services = [ordered]@{}
    $script:InvProjectName = ''
    foreach ($f in $Files) {
        $text = Read-InvTextFile $f
        try { $doc = ConvertFrom-InvYaml $text } catch { Add-InvMessage 'エラー' (Get-InvRelativePath $script:InvRoot $f) ('YAML を解析できませんでした: ' + $_.Exception.Message); continue }
        $pn = Get-YText $doc 'name'; if ($pn) { $script:InvProjectName = Expand-InvCompose $pn }
        if (Get-YChild $doc 'include') { Add-InvMessage '注意' (Get-InvRelativePath $script:InvRoot $f) 'include: は解析しません。取り込まれる compose ファイルは -ComposeFile で追加してください。' }
        $svcs = Get-YChild $doc 'services'
        if ($null -eq $svcs -or $svcs.K -ne 'map') { continue }
        foreach ($name in $svcs.V.Keys) {
            $node = $svcs.V[$name]
            if (-not $services.Contains($name)) {
                $kl = $node.L; if ($null -ne $node.PSObject.Properties['KeyLine']) { $kl = $node.KeyLine }
                $services[$name] = [pscustomobject]@{ Name = $name; ComposeFile = $f; ComposeLine = $kl; Keys = @{}; HasBuild = $false; ContextDir = ''; DockerfilePath = ''; DockerfileLabel = ''; DockerfileText = ''
                    Target = ''; BuildArgs = @{}; Image = ''; VersionHints = @{}; Analysis = $null; UsedAsBaseBy = (New-Object System.Collections.Generic.List[string]); Role = ''; TaskContainers = (New-Object System.Collections.Generic.List[object]); Error = '' }
            }
            if ($node.K -ne 'map') { continue }
            if (Get-YChild $node 'extends') { Add-InvMessage '注意' (Get-InvRelativePath $script:InvRoot $f) "サービス $name の extends: は解析しません。" }
            foreach ($k in $node.V.Keys) { $services[$name].Keys[$k] = @{ Node = $node.V[$k]; File = $f } }
        }
    }
    if (-not $script:InvProjectName -and $Files.Count -gt 0) { $script:InvProjectName = ([System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($Files[0]))).ToLowerInvariant() }
    return $services
}

function Initialize-InvServiceBuild {
    param($Svc)
    $b = Get-InvSvcNode $Svc 'build'
    $Svc.Image = Get-InvSvcText $Svc 'image'
    if ($null -eq $b) { return }
    $baseDir = [System.IO.Path]::GetDirectoryName($Svc.Keys['build'].File)
    $ctxRel = '.'; $df = $null; $inline = $null
    if ($b.K -eq 'scalar') { $ctxRel = Expand-InvCompose ([string]$b.V) }
    elseif ($b.K -eq 'map') {
        $c = Get-YText $b 'context'; if ($c) { $ctxRel = Expand-InvCompose $c }
        $df = Get-YText $b 'dockerfile'; if ($df) { $df = Expand-InvCompose $df }
        $inline = Get-YText $b 'dockerfile_inline'
        $t = Get-YText $b 'target'; if ($t) { $Svc.Target = Expand-InvCompose $t }
        $args0 = Get-InvMapOrList (Get-YChild $b 'args')
        foreach ($k in $args0.Keys) { if ($null -ne $args0[$k].Value) { $Svc.BuildArgs[$k] = $args0[$k].Value } }
    }
    if ($ctxRel -match '^(https?://|git@|github\.com)') { $Svc.Error = 'build.context がリモート (Git URL) のため解析できません: ' + $ctxRel; return }
    $Svc.HasBuild = $true
    if ([System.IO.Path]::IsPathRooted($ctxRel)) { $Svc.ContextDir = [System.IO.Path]::GetFullPath($ctxRel) } else { $Svc.ContextDir = Join-InvDiskPath $baseDir $ctxRel }
    if ($inline) {
        $Svc.DockerfileText = $inline; $Svc.DockerfileLabel = (Get-InvSvcSource $Svc 'build' $null) + ' (dockerfile_inline)'; $Svc.DockerfilePath = ''
        return
    }
    if (-not $df) { $df = 'Dockerfile'; if (-not [System.IO.File]::Exists((Join-InvDiskPath $Svc.ContextDir 'Dockerfile')) -and [System.IO.File]::Exists((Join-InvDiskPath $Svc.ContextDir 'Containerfile'))) { $df = 'Containerfile' } }
    if ([System.IO.Path]::IsPathRooted($df)) { $Svc.DockerfilePath = [System.IO.Path]::GetFullPath($df) } else { $Svc.DockerfilePath = Join-InvDiskPath $Svc.ContextDir $df }
    $Svc.DockerfileLabel = Get-InvRelativePath $script:InvRoot $Svc.DockerfilePath
    if (-not [System.IO.File]::Exists($Svc.DockerfilePath)) { $Svc.Error = 'Dockerfile が見つかりません: ' + $Svc.DockerfileLabel; $Svc.HasBuild = $false; return }
    $Svc.DockerfileText = Read-InvTextFile $Svc.DockerfilePath
}

function ConvertTo-InvImageKey {
    param([string]$Image)
    if (-not $Image) { return '' }
    $i = $Image.Trim().ToLowerInvariant()
    foreach ($p in @('docker.io/library/', 'docker.io/', 'index.docker.io/library/')) { if ($i.StartsWith($p)) { $i = $i.Substring($p.Length) } }
    $ls = $i.LastIndexOf('/'); $c = $i.LastIndexOf(':')
    if ($c -le $ls) { $i += ':latest' }
    return $i
}

# ---------------------------------------------------------------- 全体の解析
function Invoke-InvInventory {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][hashtable]$Config,
        [string[]]$ComposeFile,
        [string[]]$EvidencePath,
        [string[]]$BaselinePath
    )
    $script:Cfg = $Config
    $script:InvRoot = [System.IO.Path]::GetFullPath($Root)
    $script:InvContextCache = @{}
    Reset-InvMessages
    $files = Find-InvComposeFiles $script:InvRoot $ComposeFile
    $script:InvComposeEnv = @{}
    $services = [ordered]@{}
    if ($files.Count -gt 0) {
        $script:InvComposeEnv = Read-InvDotEnv (Join-InvDiskPath ([System.IO.Path]::GetDirectoryName($files[0])) '.env')
        $services = Read-InvComposeServices $files
        foreach ($s in $services.Values) { Initialize-InvServiceBuild $s; if ($s.Error) { Add-InvMessage '警告' $s.Name $s.Error } }
    } else {
        Add-InvMessage '注意' '.' 'compose ファイルが見つからないため、フォルダ内の Dockerfile / Containerfile をそれぞれ 1 つのイメージとして解析しました。'
        foreach ($df in (Find-InvDockerfiles $script:InvRoot)) {
            $rel = Get-InvRelativePath $script:InvRoot ([System.IO.Path]::GetDirectoryName($df))
            $nm = $rel; if ($nm -eq '.') { $nm = [System.IO.Path]::GetFileName($script:InvRoot) }
            if ($services.Contains($nm)) { $nm = $nm + ' (' + [System.IO.Path]::GetFileName($df) + ')' }
            $services[$nm] = [pscustomobject]@{ Name = $nm; ComposeFile = ''; ComposeLine = 0; Keys = @{}; HasBuild = $true; ContextDir = [System.IO.Path]::GetDirectoryName($df); DockerfilePath = $df
                DockerfileLabel = (Get-InvRelativePath $script:InvRoot $df); DockerfileText = (Read-InvTextFile $df); Target = ''; BuildArgs = @{}; Image = ''; VersionHints = @{}; Analysis = $null
                UsedAsBaseBy = (New-Object System.Collections.Generic.List[string]); Role = ''; TaskContainers = (New-Object System.Collections.Generic.List[object]); Error = '' }
        }
    }
    if ($services.Count -eq 0) { throw '解析できるサービス (compose の services / Dockerfile) が見つかりませんでした。選択したフォルダを確認してください。' }

    # ローカルでビルドするイメージ名 → サービス
    $script:InvLocalImages = @{}
    foreach ($s in $services.Values) {
        if (-not $s.HasBuild) { continue }
        $names = @()
        if ($s.Image) { $names += $s.Image }
        if ($script:InvProjectName) { $names += ('{0}-{1}' -f $script:InvProjectName, $s.Name); $names += ('{0}_{1}' -f $script:InvProjectName, $s.Name) }
        foreach ($n in $names) { $script:InvLocalImages[(ConvertTo-InvImageKey $n)] = $s }
    }
    $script:InvServices = $services
    $script:InvAnalyzing = @{}
    $resolver = @{ Func = {
            param($img)
            $k = ConvertTo-InvImageKey $img
            if (-not $script:InvLocalImages.ContainsKey($k)) { return $null }
            $base = $script:InvLocalImages[$k]
            return (Get-InvServiceAnalysis $base $script:InvCurrentResolver)
        }
    }
    $script:InvCurrentResolver = $resolver
    foreach ($s in $services.Values) { if ($s.HasBuild) { [void](Get-InvServiceAnalysis $s $resolver) } }

    # 他サービスのベースとしてだけ使われるサービス
    foreach ($s in $services.Values) {
        if (-not $s.Analysis) { continue }
        $root0 = $s.Analysis.Chain[0]
        if ($root0.ParentService) { $root0.ParentService.Svc.UsedAsBaseBy.Add($s.Name) }
    }
    # タスク定義
    $taskDefs = Find-InvTaskDefinitions $script:InvRoot
    foreach ($td in $taskDefs) { foreach ($c in $td.Containers) { Set-InvTaskContainerService $c $services } }

    $allRows = New-Object System.Collections.Generic.List[object]
    $instr = New-Object System.Collections.Generic.List[object]
    $svcInfos = New-Object System.Collections.Generic.List[object]
    foreach ($s in $services.Values) {
        $rows = New-Object System.Collections.Generic.List[object]
        if ($s.Analysis) {
            foreach ($ir in $s.Analysis.Instructions) { $instr.Add($ir) }
            if ($s.UsedAsBaseBy.Count -gt 0) {
                $s.Role = '中間イメージ (' + ($s.UsedAsBaseBy -join ', ') + ' のベース)'
                $svcInfos.Add((New-InvServiceInfo $s $rows))
                continue
            }
            $s.Role = '実行コンテナ (ビルドあり)'
            foreach ($r in $s.Analysis.Rows) { $rows.Add($r) }
            foreach ($r in (New-InvFinalStateRows $s)) { $rows.Add($r) }
        } else {
            if ($s.Error) { $s.Role = '解析不可' } else { $s.Role = '実行コンテナ (外部イメージ)' }
            if ($s.Image) {
                $bi = Get-InvBaseImageInfo $s.Image
                $r = New-InvRow @{ Service = $s.Name; Image = $s.Name; Category = '外部イメージ'; Name = $s.Image; Version = $(if ($bi.Tag) { 'タグ ' + $bi.Tag } else { '不明' }); Method = 'compose image:'
                    Source = (Get-InvSvcSource $s 'image' $null); Kind = 'sidecar'; Intent = 'Sidecar' }
                $r.Extra['BaseInfo'] = $bi
                $rows.Add($r)
            }
        }
        foreach ($r in (New-InvComposeRows $s)) { $rows.Add($r) }
        foreach ($r in (New-InvTaskDefRows $s)) { $rows.Add($r) }
        foreach ($r in (New-InvPortRows $s)) { $rows.Add($r) }
        $corpus = Get-InvServiceCorpus $s $rows
        foreach ($r in (New-InvJavaAgentRows $s $rows $corpus)) { $rows.Add($r) }
        Set-InvReferences $rows $corpus
        $ctxInfo = Get-InvServiceContextInfo $s $rows $corpus
        foreach ($r in $rows) { Resolve-InvRowStatus $r $s $ctxInfo }
        $svcInfos.Add((New-InvServiceInfo $s $rows))
        foreach ($r in $rows) { $allRows.Add($r) }
    }
    # 実機の確認結果
    $baseline = $null
    if ($BaselinePath -and $BaselinePath.Count -gt 0) { $baseline = Import-InvEvidence $BaselinePath[0] }
    foreach ($ep in @($EvidencePath)) {
        if (-not $ep) { continue }
        $ev = Import-InvEvidence $ep
        $target = $null
        if ($ev.Service -and $services.Contains($ev.Service)) { $target = $ev.Service }
        if (-not $target) { foreach ($si in $svcInfos) { if ($si.Role -like '実行コンテナ (ビルドあり)*') { $target = $si.Name; break } } }
        if (-not $target) { Add-InvMessage '警告' $ep '実機の確認結果を当てはめるサービスが見つかりません。'; continue }
        $svcRows = @($allRows | Where-Object { $_.Service -eq $target })
        $extra = Set-InvEvidence $svcRows $ev $baseline $target
        foreach ($r in $extra) { $allRows.Add($r) }
        foreach ($si in $svcInfos) { if ($si.Name -eq $target) { $si.Evidence = ('{0} ({1})' -f (Get-InvRelativePath $script:InvRoot $ep), $ev.Date) } }
    }
    # 並べ替えと番号
    $seq = 0; foreach ($r in $allRows) { $seq++; $r.Extra['Seq'] = $seq }
    $svcOrder = @{}; $i = 0; foreach ($s in $services.Keys) { $svcOrder[$s] = $i; $i++ }
    $sorted = @($allRows | Sort-Object -Property @{ Expression = { $o = $svcOrder[$_.Service]; if ($null -eq $o) { 999 } else { $o } } }, @{ Expression = { if ($_.InFinal) { 0 } else { 1 } } }, @{ Expression = { $ix = [array]::IndexOf($script:InvCategoryOrder, $_.Category); if ($ix -lt 0) { 900 } else { $ix } } }, @{ Expression = { $_.Extra['Seq'] } })
    $n = 0; foreach ($r in $sorted) { $n++; $r.Extra['No'] = $n }
    return [pscustomobject]@{
        Root = $script:InvRoot; ComposeFiles = $files; Services = $svcInfos; Rows = $sorted; Instructions = $instr; Messages = $script:InvMessages.ToArray()
        TaskDefinitions = $taskDefs; Generated = (Get-Date); ToolVersion = $script:InvToolVersion; Evaluation = $Config.Evaluation; Baseline = $baseline
    }
}

function Find-InvDockerfiles {
    param([string]$Root)
    $out = New-Object System.Collections.Generic.List[string]
    $stack = New-Object System.Collections.Generic.Stack[string]; $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        foreach ($f in [System.IO.Directory]::GetFiles($d)) { $n = [System.IO.Path]::GetFileName($f); if ($n -match '^(Dockerfile|Containerfile)(\.[\w.-]+)?$' -or $n -match '\.(dockerfile|containerfile)$') { if ($n -notmatch '\.dockerignore$') { $out.Add($f) } } }
        foreach ($sd in [System.IO.Directory]::GetDirectories($d)) { if (-not (Test-InvLike ([System.IO.Path]::GetFileName($sd)) $script:Cfg.IgnoreDirectories)) { $stack.Push($sd) } }
    }
    return , $out.ToArray()
}

function Get-InvServiceAnalysis {
    param($Svc, $Resolver)
    if ($Svc.Analysis) { return $Svc.Analysis }
    if ($script:InvAnalyzing.ContainsKey($Svc.Name)) { Add-InvMessage 'エラー' $Svc.Name 'イメージの継承が循環しています。'; return $null }
    $script:InvAnalyzing[$Svc.Name] = $true
    try { $Svc.Analysis = Invoke-InvBuildAnalysis -Svc $Svc -ResolveLocalImage $Resolver }
    catch { $Svc.Error = $_.Exception.Message; Add-InvMessage 'エラー' $Svc.DockerfileLabel ('Dockerfile を解析できませんでした: ' + $_.Exception.Message) }
    $script:InvAnalyzing.Remove($Svc.Name)
    return $Svc.Analysis
}

function New-InvServiceInfo {
    param($Svc, $Rows)
    $base = ''; $user = ''; $start = ''; $stage = ''
    if ($Svc.Analysis) {
        $f = $Svc.Analysis.Final; $root0 = $Svc.Analysis.Chain[0]
        if ($root0.BaseInfo) { $base = $root0.BaseInfo.Image } elseif ($root0.ParentService) { $base = 'サービス ' + $root0.ParentService.ServiceName + ' のイメージ' }
        $user = $f.User; if (-not $user) { $user = '(ベースイメージの既定)' }
        $stage = $f.Name; if (-not $stage) { $stage = '#' + $f.Index }
        $parts = @(); if ($f.Entrypoint) { $parts += $f.Entrypoint.Text }; if ($f.Cmd) { $parts += $f.Cmd.Text }; $start = ($parts -join ' ')
    } elseif ($Svc.Image) { $base = $Svc.Image }
    $cnt = @{}; foreach ($r in $Rows) { $k = [string]$r.Evaluation; if (-not $cnt.ContainsKey($k)) { $cnt[$k] = 0 }; $cnt[$k]++ }
    $td = @($Svc.TaskContainers | ForEach-Object { $_.Label }) -join ', '
    return [pscustomobject]@{ Name = $Svc.Name; Role = $Svc.Role; Compose = (Format-InvSource $script:InvRoot $Svc.ComposeFile $Svc.ComposeLine); Context = $(if ($Svc.ContextDir) { Get-InvRelativePath $script:InvRoot $Svc.ContextDir } else { '' })
        Dockerfile = $Svc.DockerfileLabel; FinalStage = $stage; BaseImage = $base; User = $user; Start = $start; TaskDef = $td; RowCount = $Rows.Count; Counts = $cnt; Error = $Svc.Error; Evidence = '' }
}

# ---------------------------------------------------------------- 最終ステージの状態 (ユーザー・起動コマンド・ヘルスチェック・ボリューム)
function New-InvFinalStateRows {
    param($Svc)
    $out = New-Object System.Collections.Generic.List[object]
    $f = $Svc.Analysis.Final
    $lbl = Get-InvStageLabel $Svc $f
    $common = @{ Service = $Svc.Name; Image = $lbl; Stage = $f.Name; StageRef = $f; Version = '-' }
    $u = $f.User; $src = $f.UserSrc
    $r = New-InvRow ($common + @{ Category = '実行ユーザー'; Name = $(if ($u) { $u } else { '(USER 指定なし)' }); Method = 'USER'; Source = $src; Kind = 'user'; Intent = 'Info' })
    $out.Add($r)
    if ($f.Entrypoint -or $f.Cmd) {
        $parts = @(); $srcs = @()
        if ($f.Entrypoint) { $parts += $f.Entrypoint.Text; $srcs += $f.Entrypoint.Source }
        if ($f.Cmd) { $parts += $f.Cmd.Text; $srcs += $f.Cmd.Source }
        $r = New-InvRow ($common + @{ Category = '起動コマンド'; Name = (Hide-InvSecretInText ($parts -join ' ')); Method = 'ENTRYPOINT / CMD'; Source = ($srcs -join ', '); Kind = 'startcmd'; Intent = 'Info' })
        $out.Add($r)
    }
    if ($f.Healthcheck) {
        $r = New-InvRow ($common + @{ Category = 'ヘルスチェック'; Name = $f.Healthcheck.Text; Method = 'HEALTHCHECK'; Source = $f.Healthcheck.Source; Kind = 'healthcheck'; Intent = 'Info' })
        $out.Add($r)
    }
    foreach ($v in $f.Volumes) { $out.Add((New-InvRow ($common + @{ Category = 'ボリューム'; Name = $v.Path; Method = 'VOLUME'; Source = $v.Source; ContainerPath = $v.Path; Kind = 'volume'; Intent = 'Info' }))) }
    return , $out
}

# ---------------------------------------------------------------- compose の実行時設定
function New-InvComposeRows {
    param($Svc)
    $out = New-Object System.Collections.Generic.List[object]
    $common = @{ Service = $Svc.Name; Image = ($Svc.Name + ' / compose'); Category = '実行時設定(compose)'; Version = '-'; Kind = 'compose'; Intent = 'Runtime' }
    foreach ($key in @('ports', 'expose', 'volumes', 'env_file', 'secrets', 'configs', 'cap_add', 'devices')) {
        $n = Get-InvSvcNode $Svc $key
        foreach ($it in (Get-YList $n)) {
            $txt = ''
            if ($it.K -eq 'scalar') { $txt = Expand-InvCompose ([string]$it.V) }
            elseif ($it.K -eq 'map') { $p = ConvertTo-YPlain $it; $txt = (@($p.Keys | ForEach-Object { '{0}={1}' -f $_, $p[$_] }) -join ', ') ; $txt = Expand-InvCompose $txt }
            $r = New-InvRow ($common + @{ Name = ('{0}: {1}' -f $key, $txt); Method = ('compose ' + $key); Source = (Get-InvSvcSource $Svc $key $it) })
            $r.Extra['Key'] = $key; $r.Extra['Value'] = $txt
            if ($key -eq 'env_file') {
                $ef = Join-InvDiskPath ([System.IO.Path]::GetDirectoryName($Svc.Keys[$key].File)) ($txt -replace '^path=', '' -replace ',.*$', '')
                if (-not [System.IO.File]::Exists($ef)) { $r.Note = 'ファイルが見つかりません。' } else { $r.Extra['EnvFile'] = $ef }
            }
            if ($key -eq 'ports') { $pm = [regex]::Match($txt, '(?:(?:^|:)(\d+)(?:-\d+)?(?:/(\w+))?$)|(?:target=(\d+))'); if ($pm.Success) { $r.Extra['ContainerPort'] = $(if ($pm.Groups[1].Value) { $pm.Groups[1].Value } else { $pm.Groups[3].Value }) } }
            if ($key -eq 'expose') { $r.Extra['ContainerPort'] = ($txt -replace '/.*$', '') }
            $out.Add($r)
        }
    }
    $env = Get-InvMapOrList (Get-InvSvcNode $Svc 'environment')
    foreach ($k in $env.Keys) {
        $v = $env[$k].Value
        $r = New-InvRow ($common + @{ Name = ('environment: ' + $k); Method = 'compose environment'; Source = (Format-InvSource $script:InvRoot $Svc.Keys['environment'].File $env[$k].Line); Note = ('値: ' + (Hide-InvSecret $k $v $script:Cfg)) })
        $r.Extra['Key'] = 'environment'; $r.Extra['EnvName'] = $k; $r.Extra['Value'] = $v
        $out.Add($r)
    }
    foreach ($key in @('command', 'entrypoint', 'user', 'privileged', 'read_only', 'network_mode', 'pid', 'init')) {
        $n = Get-InvSvcNode $Svc $key
        if ($null -eq $n) { continue }
        $txt = ''
        if ($n.K -eq 'scalar') { $txt = Expand-InvCompose ([string]$n.V) } else { $txt = (@(Get-YList $n | ForEach-Object { Expand-InvCompose ([string]$_.V) }) -join ' ') }
        $r = New-InvRow ($common + @{ Name = ('{0}: {1}' -f $key, (Hide-InvSecretInText $txt)); Method = ('compose ' + $key); Source = (Get-InvSvcSource $Svc $key $null) })
        $r.Extra['Key'] = $key; $r.Extra['Value'] = $txt
        $out.Add($r)
    }
    $hc = Get-InvSvcNode $Svc 'healthcheck'
    if ($hc -and $hc.K -eq 'map') {
        $t = Get-YChild $hc 'test'; $txt = ''
        if ($t) { if ($t.K -eq 'scalar') { $txt = [string]$t.V } else { $txt = (@(Get-YList $t | ForEach-Object { [string]$_.V }) -join ' ') } }
        $r = New-InvRow ($common + @{ Name = ('healthcheck: ' + $txt); Method = 'compose healthcheck'; Source = (Get-InvSvcSource $Svc 'healthcheck' $null) })
        $r.Extra['Key'] = 'healthcheck'; $r.Extra['Value'] = $txt
        $out.Add($r)
    }
    return , $out
}

# ---------------------------------------------------------------- ECS タスク定義
function Find-InvTaskDefinitions {
    param([string]$Root)
    $out = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Generic.Stack[string]; $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        foreach ($f in [System.IO.Directory]::GetFiles($d, '*.json')) {
            $fi = New-Object System.IO.FileInfo($f); if ($fi.Length -gt 5MB) { continue }
            $text = Read-InvTextFile $f
            if ($text.IndexOf('"containerDefinitions"') -lt 0) { continue }
            try { $j = ConvertFrom-Json $text } catch { Add-InvMessage '警告' (Get-InvRelativePath $Root $f) ('タスク定義の JSON を解析できませんでした: ' + $_.Exception.Message); continue }
            if ($null -ne $j.PSObject.Properties['taskDefinition']) { $j = $j.taskDefinition }
            $family = ''; if ($null -ne $j.PSObject.Properties['family']) { $family = $j.family }
            $lines = $text -split "`r?`n"
            $containers = @()
            foreach ($c in @($j.containerDefinitions)) {
                $nm = [string]$c.name
                $ln = 0; for ($i = 0; $i -lt $lines.Length; $i++) { if ($lines[$i] -match ('"name"\s*:\s*"' + [regex]::Escape($nm) + '"')) { $ln = $i + 1; break } }
                $containers += [pscustomobject]@{ Name = $nm; Def = $c; File = $f; Line = $ln; Family = $family; Label = ('{0}/{1}' -f $family, $nm); Service = $null }
            }
            $out.Add([pscustomobject]@{ File = $f; Family = $family; Containers = $containers })
        }
        foreach ($sd in [System.IO.Directory]::GetDirectories($d)) { if (-not (Test-InvLike ([System.IO.Path]::GetFileName($sd)) $script:Cfg.IgnoreDirectories)) { $stack.Push($sd) } }
    }
    return , $out.ToArray()
}

function Set-InvTaskContainerService {
    param($C, $Services)
    $img = ''; if ($null -ne $C.Def.PSObject.Properties['image']) { $img = ([string]$C.Def.image).ToLowerInvariant() }
    foreach ($s in $Services.Values) { if ($s.Name -ieq $C.Name) { $C.Service = $s; break } }
    if (-not $C.Service) {
        foreach ($s in $Services.Values) {
            $cands = @(); if ($s.Image) { $cands += ($s.Image.ToLowerInvariant() -replace ':[^/:]+$', '' -replace '^.*/', '') }; $cands += $s.Name.ToLowerInvariant()
            foreach ($cd in $cands) { if ($cd -and $img -match ('(^|/)' + [regex]::Escape($cd) + '(:|@|$)')) { $C.Service = $s; break } }
            if ($C.Service) { break }
        }
    }
    if ($C.Service) { $C.Service.TaskContainers.Add($C) }
    else { Add-InvMessage '情報' (Get-InvRelativePath $script:InvRoot $C.File) ('タスク定義のコンテナ {0} に対応する compose サービスが見つかりません (名前かイメージ名で対応付けます)。' -f $C.Name) }
}

function New-InvTaskDefRows {
    param($Svc)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($c in $Svc.TaskContainers) {
        $d = $c.Def
        $common = @{ Service = $Svc.Name; Image = ('ECS ' + $c.Label); Category = 'ECSタスク定義'; Version = '-'; Kind = 'ecs'; Intent = 'Runtime'; Source = (Format-InvSource $script:InvRoot $c.File $c.Line) }
        if ($null -ne $d.PSObject.Properties['image']) { $r = New-InvRow ($common + @{ Name = ('image: ' + $d.image); Method = 'containerDefinitions.image' }); $r.Extra['Key'] = 'image'; $out.Add($r) }
        foreach ($pm in @($d.portMappings)) { if ($null -eq $pm) { continue }; $r = New-InvRow ($common + @{ Name = ('portMappings: {0}/{1}' -f $pm.containerPort, $(if ($pm.protocol) { $pm.protocol } else { 'tcp' })); Method = 'portMappings' }); $r.Extra['Key'] = 'port'; $r.Extra['ContainerPort'] = [string]$pm.containerPort; $out.Add($r) }
        foreach ($e in @($d.environment)) { if ($null -eq $e) { continue }; $r = New-InvRow ($common + @{ Name = ('environment: ' + $e.name); Method = 'environment'; Note = ('値: ' + (Hide-InvSecret $e.name ([string]$e.value) $script:Cfg)) }); $r.Extra['Key'] = 'environment'; $r.Extra['EnvName'] = $e.name; $r.Extra['Value'] = [string]$e.value; $out.Add($r) }
        foreach ($e in @($d.secrets)) { if ($null -eq $e) { continue }; $r = New-InvRow ($common + @{ Name = ('secrets: ' + $e.name); Method = 'secrets (valueFrom)'; Note = ('参照先: ' + $e.valueFrom) }); $r.Extra['Key'] = 'secrets'; $out.Add($r) }
        foreach ($k in @('user', 'readonlyRootFilesystem', 'privileged', 'essential')) { if ($null -ne $d.PSObject.Properties[$k]) { $r = New-InvRow ($common + @{ Name = ('{0}: {1}' -f $k, $d.$k); Method = $k }); $r.Extra['Key'] = $k; $r.Extra['Value'] = [string]$d.$k; $out.Add($r) } }
        foreach ($k in @('entryPoint', 'command')) { if ($null -ne $d.PSObject.Properties[$k] -and $d.$k) { $r = New-InvRow ($common + @{ Name = ('{0}: {1}' -f $k, (Hide-InvSecretInText (@($d.$k) -join ' '))); Method = $k }); $r.Extra['Key'] = $k; $r.Extra['Value'] = (@($d.$k) -join ' '); $out.Add($r) } }
        if ($null -ne $d.PSObject.Properties['healthCheck'] -and $d.healthCheck) { $r = New-InvRow ($common + @{ Name = ('healthCheck: ' + (@($d.healthCheck.command) -join ' ')); Method = 'healthCheck' }); $r.Extra['Key'] = 'healthcheck'; $r.Extra['Value'] = (@($d.healthCheck.command) -join ' '); $out.Add($r) }
        if ($null -ne $d.PSObject.Properties['linuxParameters'] -and $d.linuxParameters) {
            $lp = $d.linuxParameters
            if ($null -ne $lp.PSObject.Properties['initProcessEnabled']) { $r = New-InvRow ($common + @{ Name = ('linuxParameters.initProcessEnabled: ' + $lp.initProcessEnabled); Method = 'linuxParameters' }); $r.Extra['Key'] = 'init'; $out.Add($r) }
            if ($null -ne $lp.PSObject.Properties['capabilities'] -and $lp.capabilities -and $lp.capabilities.add) { $r = New-InvRow ($common + @{ Name = ('capabilities.add: ' + (@($lp.capabilities.add) -join ', ')); Method = 'linuxParameters' }); $r.Extra['Key'] = 'cap_add'; $out.Add($r) }
        }
        foreach ($m in @($d.mountPoints)) { if ($null -eq $m) { continue }; $r = New-InvRow ($common + @{ Name = ('mountPoints: {0} → {1}' -f $m.sourceVolume, $m.containerPath); Method = 'mountPoints'; ContainerPath = $m.containerPath }); $r.Extra['Key'] = 'mount'; $out.Add($r) }
    }
    return , $out
}

# ---------------------------------------------------------------- ポート
function New-InvPortRows {
    param($Svc)
    $ports = [ordered]@{}
    function Add-P([string]$num, [string]$proto, [string]$how, [string]$src) {
        if (-not $num) { return }
        if (-not $proto) { $proto = 'tcp' }
        $p = $num + '/' + $proto.ToLowerInvariant()
        if (-not $ports.Contains($p)) { $ports[$p] = [pscustomobject]@{ Port = $num; Key = $p; Hows = (New-Object System.Collections.Generic.List[string]); Srcs = (New-Object System.Collections.Generic.List[string]); Ecs = $false } }
        if (-not $ports[$p].Hows.Contains($how)) { $ports[$p].Hows.Add($how) }
        if ($src -and -not $ports[$p].Srcs.Contains($src)) { $ports[$p].Srcs.Add($src) }
    }
    if ($Svc.Analysis) { foreach ($e in $Svc.Analysis.Final.Exposes) { Add-P $e.Port $e.Proto 'EXPOSE' $e.Source } }
    foreach ($key in @('ports', 'expose')) {
        foreach ($it in (Get-YList (Get-InvSvcNode $Svc $key))) {
            $txt = ''; if ($it.K -eq 'scalar') { $txt = Expand-InvCompose ([string]$it.V) } elseif ($it.K -eq 'map') { $txt = 'target=' + (Get-YText $it 'target') }
            $proto = ''
            if ($it.K -eq 'map') { $proto = Get-YText $it 'protocol' }
            $pm = [regex]::Match($txt, '(?:(?:^|:)(\d+)(?:-\d+)?(?:/(\w+))?$)|(?:target=(\d+))')
            if ($pm.Success) { $p = $pm.Groups[1].Value; if (-not $p) { $p = $pm.Groups[3].Value }; if (-not $proto) { $proto = $pm.Groups[2].Value }; Add-P $p $proto ('compose ' + $key) (Get-InvSvcSource $Svc $key $it) }
        }
    }
    foreach ($c in $Svc.TaskContainers) { foreach ($pm in @($c.Def.portMappings)) { if ($null -ne $pm) { $p = [string]$pm.containerPort; $pr = [string]$pm.protocol; if (-not $pr) { $pr = 'tcp' }; Add-P $p $pr 'ECS portMappings' (Format-InvSource $script:InvRoot $c.File $c.Line); $ports[$p + '/' + $pr.ToLowerInvariant()].Ecs = $true } } }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($p in $ports.Values) {
        $r = New-InvRow @{ Service = $Svc.Name; Image = ($Svc.Name + ' / 最終'); Category = '公開ポート'; Name = $p.Key; Version = '-'; Method = ($p.Hows -join ' / '); Source = ($p.Srcs -join ', '); Kind = 'port'; Intent = 'Added' }
        $r.Extra['Port'] = $p.Port; $r.Extra['Ecs'] = $p.Ecs; $r.Extra['Hows'] = $p.Hows
        $out.Add($r)
    }
    return , $out
}

# ---------------------------------------------------------------- 参照の検索
function Get-InvServiceCorpus {
    param($Svc, $Rows)
    $corpus = New-Object System.Collections.Generic.List[object]
    $vars = @{}
    if ($Svc.Analysis) {
        $f = $Svc.Analysis.Final
        foreach ($k in $f.Env.Keys) { $vars[$k] = $f.Env[$k] }
        foreach ($st in $Svc.Analysis.Chain) { foreach ($c in $Svc.Analysis.Corpus) { if ($c.Stage -eq $st) { $corpus.Add([pscustomobject]@{ Text = $c.Text; Where = $c.Where; Type = 'build'; Row = $null }) } } }
        # ベースのサービスの RUN も (継承した行の参照のため)
        $ps = $Svc.Analysis.Chain[0].ParentService
        while ($ps) { foreach ($c in $ps.Corpus) { if ($ps.Chain -contains $c.Stage) { $corpus.Add([pscustomobject]@{ Text = $c.Text; Where = $c.Where; Type = 'build'; Row = $null }) } }; $ps = $ps.Chain[0].ParentService }
        if ($f.Entrypoint) { $corpus.Add([pscustomobject]@{ Text = $f.Entrypoint.Text; Where = "$($f.Entrypoint.Source) (ENTRYPOINT)"; Type = 'runtime'; Row = $null }) }
        if ($f.Cmd) { $corpus.Add([pscustomobject]@{ Text = $f.Cmd.Text; Where = "$($f.Cmd.Source) (CMD)"; Type = 'runtime'; Row = $null }) }
        if ($f.Healthcheck) { $corpus.Add([pscustomobject]@{ Text = $f.Healthcheck.Text; Where = "$($f.Healthcheck.Source) (HEALTHCHECK)"; Type = 'runtime'; Row = $null }) }
        foreach ($k in $f.Env.Keys) { $corpus.Add([pscustomobject]@{ Text = ('{0}={1}' -f $k, $f.Env[$k]); Where = ('{0} (ENV {1})' -f $f.EnvSrc[$k], $k); Type = 'env'; Row = $null; EnvName = $k }) }
    }
    foreach ($r in $Rows) {
        if (-not $r.InFinal -or $r.Removed -or $r.Missing) { continue }
        if ($r.Extra.ContainsKey('Content') -and $r.Extra['Content']) {
            $corpus.Add([pscustomobject]@{ Text = (Expand-InvVariables ([string]$r.Extra['Content']) $vars); Where = ('{0} ({1})' -f $r.ContainerPath, $r.Source); Type = 'file'; Row = $r })
        }
        if ($r.Kind -eq 'compose' -or $r.Kind -eq 'ecs') {
            $v = [string]$r.Extra['Value']
            if ($v) {
                $t = 'runtime'; $en = $null; if ($r.Extra['Key'] -eq 'environment') { $t = 'env'; $en = $r.Extra['EnvName']; $v = ('{0}={1}' -f $en, $v) }
                $corpus.Add([pscustomobject]@{ Text = $v; Where = ('{0} ({1})' -f $r.Source, $r.Method); Type = $t; Row = $r; EnvName = $en })
            }
            if ($r.Extra.ContainsKey('EnvFile')) { $corpus.Add([pscustomobject]@{ Text = (Read-InvTextFile $r.Extra['EnvFile']); Where = (Get-InvRelativePath $script:InvRoot $r.Extra['EnvFile']); Type = 'env'; Row = $r }) }
        }
    }
    return , $corpus
}

function Set-InvReferences {
    param($Rows, $Corpus)
    foreach ($r in $Rows) {
        if (-not $r.InFinal -or $r.Kind -in @('env', 'compose', 'ecs', 'port', 'user', 'startcmd', 'healthcheck', 'base', 'bundle', 'volume', 'pkgupdate', 'pkgremove', 'edit')) { continue }
        $pats = New-Object System.Collections.Generic.List[string]
        foreach ($p in $r.Paths) { if ($p -and $p.Length -gt 1) { $pats.Add('(?<![\w.-])' + [regex]::Escape($p.TrimEnd('/')) + '(?![\w.-])') } }
        if ($r.Kind -in @('script', 'cli', 'jvmconf', 'configfile', 'binary', 'serverconfig', 'jar') -and $r.ContainerPath) {
            $bn = [System.IO.Path]::GetFileName($r.ContainerPath.TrimEnd('/'))
            if ($bn.Length -ge 4) { $pats.Add('(?<![\w.-])' + [regex]::Escape($bn) + '(?![\w-]|\.\w)') }
        }
        foreach ($k in $r.RefKeys) { if ($k) { $pats.Add('(?<![\w.:@-])' + [regex]::Escape($k) + '(?=$|[\s;|&)''"`])') } }
        if ($r.Kind -eq 'module' -and $r.Extra['ModuleName']) { $pats.Add('(?<![\w.])' + [regex]::Escape($r.Extra['ModuleName']) + '(?![\w.])') }
        if ($pats.Count -eq 0) { continue }
        $rx = '(?:' + ($pats -join '|') + ')'
        foreach ($c in $Corpus) {
            if ($c.Row -eq $r) { continue }
            if ($r.Source -and $c.Where.StartsWith($r.Source + ' ')) { continue }   # 自分を導入した命令自体は使用箇所に数えない
            if ($c.Type -eq 'build' -and -not (Test-InvBuildRefOrder $r $c)) { continue }
            if ($r.Kind -eq 'module' -and $c.Row -and $c.Row.Kind -eq 'module') { continue }
            if ([regex]::IsMatch([string]$c.Text, $rx)) {
                $lab = $c.Where
                if (-not $r.Refs.Contains($lab)) { $r.Refs.Add($lab) }
                if ($c.Type -eq 'runtime' -or $c.Type -eq 'env') { $r.Extra['RuntimeRef'] = $true }
                if ($c.Type -eq 'file') { $r.Extra['FileRef'] = $true; if ($c.Row.Kind -eq 'serverconfig') { $r.Extra['ConfigRef'] = $c.Row }; if ($c.Row.Kind -eq 'cli') { $r.Extra['CliRef'] = $c.Row }; if ($c.Row.Kind -eq 'script') { $r.Extra['ScriptRef'] = $c.Row } }
                if ($c.Type -eq 'build') { $r.Extra['BuildRef'] = $true }
            }
        }
    }
}

function Test-InvBuildRefOrder {
    # ビルド時 (RUN) の参照は、その行が導入された後の命令だけを数える
    param($Row, $Entry)
    $rm = [regex]::Match([string]$Row.Source, '^(.*):(\d+)$'); $cm = [regex]::Match([string]$Entry.Where, '^(.*):(\d+) ')
    if (-not $rm.Success -or -not $cm.Success) { return $true }
    if ($rm.Groups[1].Value -eq $cm.Groups[1].Value) { return ([int]$cm.Groups[2].Value -gt [int]$rm.Groups[2].Value) }
    return ([string]$Row.Image -like '*(ベース:*')   # 別の Dockerfile: 継承した行に対する、後のイメージからの参照だけ数える
}

function New-InvJavaAgentRows {
    # -javaagent:パス の指定を探し、対応する jar 行に印を付ける。jar が見つからない指定は行を追加する
    param($Svc, $Rows, $Corpus)
    $out = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($c in $Corpus) {
        if ($c.Type -eq 'build') { continue }
        foreach ($m in [regex]::Matches([string]$c.Text, '-javaagent:([^\s"''=]+)')) {
            $p = $m.Groups[1].Value
            $holder = '設定ファイル'
            if ($c.PSObject.Properties['EnvName'] -and $c.EnvName) { $holder = $c.EnvName }
            $hit = $false
            foreach ($r in $Rows) {
                if ($r.Removed -or -not $r.InFinal) { continue }
                if ($r.Paths -contains $p) { $r.Extra['JavaAgent'] = @{ Where = $c.Where; Var = $holder }; $r.Category = 'Javaエージェント'; $hit = $true }
            }
            if (-not $hit -and -not $seen.ContainsKey($p)) {
                $seen[$p] = $true
                $r = New-InvRow @{ Service = $Svc.Name; Image = ($Svc.Name + ' / 最終'); Category = 'Javaエージェント'; Name = [System.IO.Path]::GetFileName($p); Method = ('-javaagent (' + $holder + ')'); ContainerPath = $p; Source = $c.Where; Kind = 'javaagentref'; Intent = 'Added' }
                $r.Extra['JavaAgent'] = @{ Where = $c.Where; Var = $holder }
                $out.Add($r)
            }
        }
    }
    return , $out
}

function Get-InvServiceContextInfo {
    param($Svc, $Rows, $Corpus)
    $env = @{}; $path = $script:Cfg.DefaultPath; $jboss = $script:Cfg.DefaultJbossHome; $baseRule = $null; $user = ''
    if ($Svc.Analysis) {
        $f = $Svc.Analysis.Final
        foreach ($k in $f.Env.Keys) { $env[$k] = $f.Env[$k] }
        if ($env.ContainsKey('PATH')) { $path = $env['PATH'] }
        if ($env.ContainsKey('JBOSS_HOME')) { $jboss = $env['JBOSS_HOME'] }
        $r0 = $Svc.Analysis.Chain[0]
        while ($r0.ParentService) { $r0 = $r0.ParentService.Chain[0] }
        if ($r0.BaseInfo) { $baseRule = $r0.BaseInfo.Rule }
        $user = $f.User
    }
    # 起動時に使うサーバー設定ファイル (-c / --server-config)
    $active = 'standalone.xml'; $activeSrc = '既定'
    # 起動コマンド・compose・ECS の指定を優先し、次にスクリプト、最後にその他のファイル (CLI の embed-server は対象外)
    $found = $false
    foreach ($pass in 1..3) {
        foreach ($c in $Corpus) {
            if ($c.Type -eq 'build') { continue }
            $isScript = ($c.Type -eq 'file' -and $c.Row -and $c.Row.Kind -in @('script', 'jvmconf'))
            if ($pass -eq 1 -and $c.Type -eq 'file') { continue }
            if ($pass -eq 2 -and -not $isScript) { continue }
            if ($pass -eq 3 -and ($c.Type -ne 'file' -or $isScript -or ($c.Row -and $c.Row.Kind -eq 'cli'))) { continue }
            $m = [regex]::Match([string]$c.Text, '(?:\s-c[\s=]+|--server-config[\s=]+)["'']?([\w.-]+\.xml)')
            if ($m.Success) { $active = $m.Groups[1].Value; $activeSrc = $c.Where; $found = $true; break }
        }
        if ($found) { break }
    }
    $optsAppend = $false
    if ($baseRule -and $baseRule.Name -match 'EAP|OpenJDK') { $optsAppend = $true }
    foreach ($c in $Corpus) { if ($c.Type -eq 'file' -and ([string]$c.Text).Contains('JAVA_OPTS_APPEND')) { $optsAppend = $true } }
    $mwEap = $false; foreach ($r in $Rows) { if ($r.InFinal -and -not $r.Removed -and (($r.Kind -eq 'bundle' -and $r.Name -like '*EAP*') -or ($r.Kind -eq 'mwinstall' -and $r.Name -like '*EAP*'))) { $mwEap = $true } }
    $ecs = ($Svc.TaskContainers.Count -gt 0)
    $ecsHc = $false; foreach ($c in $Svc.TaskContainers) { if ($null -ne $c.Def.PSObject.Properties['healthCheck'] -and $c.Def.healthCheck) { $ecsHc = $true } }
    $scannerOff = $false
    foreach ($r in $Rows) { if ($r.Kind -eq 'serverconfig' -and $r.Extra['ServerConfig'] -and $r.ContainerPath -like ('*/' + $active) -and $r.Extra['ServerConfig'].ScannerDisabled) { $scannerOff = $true } }
    return [pscustomobject]@{ Env = $env; PathDirs = @($path.Split(':') | Where-Object { $_ }); JbossHome = $jboss; BaseRule = $baseRule; ActiveConfig = $active; ActiveConfigSrc = $activeSrc
        HasEap = $mwEap; OptsAppendHonored = $optsAppend; HasEcs = $ecs; EcsHealthcheck = $ecsHc; ScannerDisabled = $scannerOff; User = $user; Rows = $Rows }
}
