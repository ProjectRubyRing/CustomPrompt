# InvRun.ps1 - RUN 命令のシェルコマンド、jboss-cli スクリプト、standalone.xml の解析

function Invoke-InvRunInstr {
    param($Svc, $Stage, [string]$Script, [string]$Src, [hashtable]$Vars)
    $lbl = Get-InvStageLabel $Svc $Stage
    $common = @{ Service = $Svc.Name; Image = $lbl; Stage = $Stage.Name; Source = $Src; StageRef = $Stage }
    $cmds = Split-InvShellCommands $Script
    $workdir = $Stage.Workdir
    $buildToolDone = $false
    foreach ($c in $cmds) {
        $w = @($c.Words)
        $name = Get-InvCommandName $w[0]
        # python3 -m pip
        if ($name -match '^python[\d.]*$' -and $w.Count -ge 3 -and $w[1] -eq '-m' -and $w[2] -match '^pip') { $name = 'pip'; $w = @('pip') + $w[3..($w.Count - 1)] }
        switch -Regex ($name) {
            '^(dnf|dnf5|yum|microdnf|tdnf)$' { Invoke-InvPkgCommand $Svc $Stage $w $name $Src $common $workdir; break }
            '^rpm$' { Invoke-InvRpmCommand $Svc $Stage $w $Src $common $workdir; break }
            '^pip[\d.]*$' {
                if ($w.Count -ge 2 -and $w[1] -eq 'install') {
                    $i = 2
                    while ($i -lt $w.Count) {
                        $t = $w[$i]
                        if ($t -eq '-r' -or $t -eq '--requirement') { if ($i + 1 -lt $w.Count) { $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'Pythonパッケージ'; Name = ('requirements: ' + $w[$i + 1]); Method = 'RUN pip install -r'; Kind = 'pip'; Intent = 'Added' }))) }; $i += 2; continue }
                        if ($t.StartsWith('-')) { if ($t -in @('-i', '--index-url', '--extra-index-url', '-c', '--target', '-t', '--prefix', '--root')) { $i += 2 } else { $i++ }; continue }
                        $pv = [regex]::Match($t, '^([A-Za-z0-9_.\-\[\]]+)\s*(?:==|>=|<=|~=|!=)?\s*(.*)$')
                        $ver = '不明'; if ($pv.Groups[2].Value) { $ver = $pv.Groups[2].Value + ' (指定)' }
                        $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'Pythonパッケージ'; Name = $pv.Groups[1].Value; Version = $ver; Method = 'RUN pip install'; Kind = 'pip'; Intent = 'Added'; RefKeys = (New-InvKeyList @($pv.Groups[1].Value)) })))
                        $i++
                    }
                }
                break
            }
            '^npm$' {
                if ($w.Count -ge 2 -and $w[1] -in @('install', 'i', 'ci')) {
                    $pkgs = @($w[2..($w.Count - 1)] | Where-Object { $_ -and -not $_.StartsWith('-') })
                    if ($pkgs.Count -eq 0) { $pkgs = @('package.json の依存関係') }
                    foreach ($p in $pkgs) { $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'Node.jsパッケージ'; Name = $p; Method = ('RUN npm ' + $w[1]); Kind = 'npm'; Intent = 'Added' }))) }
                }
                break
            }
            '^(curl|wget)$' {
                $d = Get-InvDownloadSpec $w $name $workdir
                if ($d) { Add-InvDownloadRow $Stage $common $d $Script }
                break
            }
            '^(unzip|tar|jar|gunzip|bsdtar|7z|7za)$' { Invoke-InvExtract $Svc $Stage $w $name $Src $common $workdir $Script; break }
            '^chmod$' { Invoke-InvChmod $Stage $w $Src $workdir; break }
            '^rm$' { Invoke-InvRm $Stage $w $Src $workdir; break }
            '^(mv|cp)$' { Invoke-InvMoveCopy $Stage $w $name $Src $workdir; break }
            '^ln$' {
                $args2 = @($w[1..($w.Count - 1)] | Where-Object { -not $_.StartsWith('-') })
                if ($args2.Count -ge 2) {
                    $target = Join-InvUnixPath $workdir $args2[0]; $link = Join-InvUnixPath $workdir $args2[1]
                    $hit = $false
                    foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Paths -contains $target) { $r.Paths.Add($link); $r.Note = ($r.Note + (' シンボリックリンク {0} → {1} ({2})。' -f $link, $target, $Src)).Trim(); $hit = $true } }
                    if (-not $hit) { $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'シンボリックリンク'; Name = ('{0} → {1}' -f $link, $target); Method = 'RUN ln'; ContainerPath = $link; Kind = 'symlink'; Intent = 'Info' }))) }
                }
                break
            }
            '^(useradd|adduser|groupadd|addgroup)$' {
                $nm = @(); $valOpts = @('-u', '--uid', '-g', '--gid', '-G', '--groups', '-d', '--home-dir', '-s', '--shell', '-c', '--comment', '-K', '--key', '-p', '--password', '-e', '-f', '-k', '-b')
                for ($i = 1; $i -lt $w.Count; $i++) { if ($valOpts -contains $w[$i]) { $i++; continue }; if (-not $w[$i].StartsWith('-')) { $nm += $w[$i] } }
                $opt = ''; for ($i = 1; $i -lt $w.Count - 1; $i++) { if ($w[$i] -in @('-u', '--uid', '-g', '--gid')) { $opt += ('{0} {1} ' -f $w[$i], $w[$i + 1]) } }
                $last = ''; if ($nm.Count -gt 0) { $last = $nm[$nm.Count - 1] }
                $kind = 'OSユーザー'; if ($name -like '*group*') { $kind = 'OSグループ' }
                $Stage.Rows.Add((New-InvRow ($common + @{ Category = $kind; Name = $last; Version = '-'; Method = ('RUN ' + $name); Kind = 'osuser'; Intent = 'Info'; Note = $opt.Trim() })))
                break
            }
            '^jboss-cli\.sh$' { Invoke-InvJbossCli $Svc $Stage $w $Src $common $workdir; break }
            '^add-user\.sh$' {
                $u = ''; $realm = 'ManagementRealm'
                for ($i = 1; $i -lt $w.Count; $i++) {
                    if ($w[$i] -in @('-u', '--user') -and $i + 1 -lt $w.Count) { $u = $w[$i + 1] }
                    if ($w[$i] -match '^--user=(.*)$') { $u = $Matches[1] }
                    if ($w[$i] -in @('-a', '--application')) { $realm = 'ApplicationRealm' }
                    if ($w[$i] -in @('-r', '--realm') -and $i + 1 -lt $w.Count) { $realm = $w[$i + 1] }
                }
                $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'EAP認証ユーザー'; Name = ('{0} ({1})' -f $u, $realm); Version = '-'; Method = 'RUN add-user.sh'; Kind = 'eapuser'; Intent = 'Added'; Note = (Hide-InvSecretInText $c.Text) })))
                break
            }
            '^keytool$' {
                $op = @($w | Where-Object { $_ -match '^-(importcert|import|genkeypair|genkey|importkeystore|delete|changealias)$' } | Select-Object -First 1)
                if ($op.Count -gt 0) {
                    $alias = ''; $ks = 'cacerts (既定)'
                    for ($i = 1; $i -lt $w.Count - 1; $i++) { if ($w[$i] -eq '-alias') { $alias = $w[$i + 1] }; if ($w[$i] -in @('-keystore', '-destkeystore')) { $ks = $w[$i + 1] }; if ($w[$i] -eq '-cacerts') { $ks = 'cacerts' } }
                    if ($w -contains '-cacerts') { $ks = 'cacerts' }
                    $Stage.Rows.Add((New-InvRow ($common + @{ Category = '証明書'; Name = ('keytool {0} {1} → {2}' -f $op[0], $alias, $ks); Version = '-'; Method = 'RUN keytool'; Kind = 'keystore'; Intent = 'Added'; ContainerPath = $ks })))
                }
                break
            }
            '^update-ca-trust$' {
                $Stage.Rows.Add((New-InvRow ($common + @{ Category = '証明書'; Name = 'OS の信頼済み CA の更新 (update-ca-trust)'; Version = '-'; Method = 'RUN update-ca-trust'; Kind = 'catrust'; Intent = 'Added' })))
                break
            }
            '^sed$' {
                if (@($w | Where-Object { $_ -match '^(-i|--in-place)' }).Count -gt 0) {
                    $files = New-Object System.Collections.Generic.List[string]; $exprSeen = $false
                    for ($i = 1; $i -lt $w.Count; $i++) {
                        $t = $w[$i]
                        if ($t -eq '-e' -or $t -eq '--expression' -or $t -eq '-f') { $exprSeen = $true; $i++; continue }
                        if ($t.StartsWith('-')) { continue }
                        if (-not $exprSeen) { $exprSeen = $true; continue }
                        $files.Add((Join-InvUnixPath $workdir $t))
                    }
                    foreach ($fp in $files) { Add-InvEditRow $Stage $common $fp 'RUN sed -i' $Src }
                }
                break
            }
            '^(mvn|mvnw|gradle|gradlew|ant|npm-run)$' {
                if (-not $buildToolDone) {
                    $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'ビルド処理'; Name = ('{0} の実行 ({1})' -f $name, (($w | Select-Object -Skip 1 -First 6) -join ' ')); Version = '-'; Method = ('RUN ' + $name); Kind = 'buildtool'; Intent = 'Info' })))
                    $buildToolDone = $true
                }
                break
            }
            '^(sh|bash|ksh|source|\.)$' {
                $sp = @($w[1..($w.Count - 1)] | Where-Object { -not $_.StartsWith('-') } | Select-Object -First 1)
                if ($sp.Count -gt 0 -and $w -notcontains '-c') { Set-InvExecutedAtBuild $Stage (Join-InvUnixPath $workdir $sp[0]) $Src }
                break
            }
            default {
                if ($w[0] -match '^(\./|/|\.\./)' -or $w[0] -match '\.sh$') { Set-InvExecutedAtBuild $Stage (Join-InvUnixPath $workdir $w[0]) $Src }
            }
        }
        foreach ($rd in $c.Redirects) {
            if ($rd -match '^/dev/' -or $rd -match '^&') { continue }
            Add-InvEditRow $Stage $common (Join-InvUnixPath $workdir $rd) ('RUN ' + $name + ' > ファイル') $Src
        }
        if ($name -eq 'cd' -and $w.Count -ge 2) { $workdir = Join-InvUnixPath $workdir $w[1] }
    }
    # ミドルウェアの更新
    foreach ($u in $script:Cfg.MiddlewareUpdateCommands) {
        if ($Script -like $u.Pattern) { $Stage.Rows.Add((New-InvRow ($common + @{ Category = 'ミドルウェア更新'; Name = $u.Name; Version = '-'; Method = 'RUN'; Kind = 'mwupdate'; Intent = 'Middleware' }))) }
    }
    # 既知ツールのインストール (ダウンロードを伴わないもの: パッケージで入れた後の設定など)
    foreach ($t in $script:Cfg.KnownTools) {
        foreach ($mk in $t.InstallMarkers) {
            if ($Script.IndexOf($mk, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $exists = $false; foreach ($r in $Stage.Rows) { if ($r.Kind -eq 'tool' -and $r.Name -eq $t.Name) { $exists = $true } }
            if ($exists) { break }
            # COPY 済みのインストーラ・アーカイブを展開して実行したケース
            $used = $false; foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Extra.ContainsKey('Tool') -and $r.Extra['Tool'].Name -eq $t.Name) { $used = $true; $r.Extra['Intermediate'] = $true } }
            if ($used) {
                $tr = New-InvRow ($common + @{ Category = $t.Category; Name = $t.Name; Method = 'RUN インストーラ実行'; ContainerPath = [string]$t.Path; Kind = 'tool'; Intent = 'Added' })
                $tr.Extra['Tool'] = $t; $tr.Exec = $true; $tr.ExecBasis = 'インストーラで配置'
                foreach ($b in $t.Binaries) { $tr.RefKeys.Add($b) }
                $Stage.Rows.Add($tr)
            }
            break
        }
    }
}

function Add-InvDownloadRow {
    # curl / wget のダウンロード 1 件を行にする。既知ツールのインストーラなら、ツール本体の行も作る
    param($Stage, [hashtable]$common, $d, [string]$Script)
    $tool = $null
    foreach ($t in $script:Cfg.KnownTools) { foreach ($p in $t.UrlPatterns) { if ($d.Url.IndexOf($p, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $tool = $t } } }
    $r = New-InvRow ($common + @{ Name = [System.IO.Path]::GetFileName($d.Dest); ContainerPath = $d.Dest; Method = ('RUN ' + $d.Command); Note = ('ダウンロード元: ' + $d.Url) })
    $r.Extra['Url'] = $d.Url
    Set-InvRowKindByPath $r $d.Dest
    if ($r.Kind -eq 'other') { $r.Kind = 'download'; $r.Category = 'ダウンロードファイル' }
    Set-InvFileDetails $r $null $d.Dest
    if ($tool) {
        $r.Extra['Tool'] = $tool
        $installed = $false
        foreach ($mk in $tool.InstallMarkers) { if ($Script.IndexOf($mk, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $installed = $true } }
        if ($installed) {
            # インストーラ (アーカイブ) は中間ファイル、ツール本体を別の行にする
            $r.Extra['Intermediate'] = $true
            $r.Category = 'インストーラ'
            $tp = $tool.Path; if (-not $tp) { $tp = '' }
            $tr = New-InvRow ($common + @{ Category = $tool.Category; Name = $tool.Name; Method = ('RUN ' + $d.Command + ' + インストーラ実行'); ContainerPath = $tp; Kind = 'tool'; Intent = 'Added'; Note = ('ダウンロード元: ' + $d.Url) })
            $tr.Extra['Tool'] = $tool; $tr.Exec = $true; $tr.ExecBasis = 'インストーラで配置'
            foreach ($b in $tool.Binaries) { $tr.RefKeys.Add($b) }
            $vm = [regex]::Match($d.Url, '(\d+\.\d+\.\d+)'); if ($vm.Success) { $tr.Version = $vm.Groups[1].Value + ' (URL から)' }
            $Stage.Rows.Add($r); $Stage.Rows.Add($tr)
            return
        }
        if ($tool.Category -eq 'Javaエージェント') { $r.Kind = 'jar'; $r.Category = 'Javaエージェント' }
        else { $r.Kind = 'binary'; $r.Category = $tool.Category; foreach ($b in $tool.Binaries) { $r.RefKeys.Add($b) } }
        $r.Name = '{0} ({1})' -f $tool.Name, $r.Name
        $vm = [regex]::Match($d.Url, '(\d+\.\d+(?:\.\d+)*)'); if ($vm.Success -and $r.Version -eq '不明') { $r.Version = $vm.Groups[1].Value + ' (URL から)' }
    }
    $Stage.Rows.Add($r)
}

function New-InvKeyList {
    param($Items)
    $l = New-Object System.Collections.Generic.List[string]
    foreach ($i in @($Items)) { if ($i) { $l.Add([string]$i) } }
    return , $l
}

function Add-InvEditRow {
    param($Stage, [hashtable]$Common, [string]$Path, [string]$Method, [string]$Src)
    if ($Path -match '^/(tmp|dev|proc)/') { return }
    foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Paths -contains $Path) { $r.Note = ($r.Note + (' {0} で編集 ({1})。' -f $Method, $Src)).Trim() } }
    $Stage.Rows.Add((New-InvRow ($Common + @{ Category = '設定変更'; Name = ('ファイル編集: ' + $Path); Version = '-'; Method = $Method; ContainerPath = $Path; Kind = 'edit'; Intent = 'Added' })))
}

function Set-InvExecutedAtBuild {
    param($Stage, [string]$Path, [string]$Src)
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        if ($r.Paths -contains $Path -and -not $r.Removed) { $r.Extra['ExecutedAtBuild'] = $Src; $r.Refs.Add("ビルド時に実行 ($Src)") }
    }
}

function Invoke-InvPkgCommand {
    param($Svc, $Stage, $W, [string]$Pm, [string]$Src, [hashtable]$Common, [string]$Workdir)
    $sub = $null; $pkgs = New-Object System.Collections.Generic.List[string]; $opts = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $W.Count; $i++) {
        $t = $W[$i]
        if ($t.StartsWith('-')) { $opts.Add($t); if ($t -in @('--setopt', '--enablerepo', '--disablerepo', '--repo', '--installroot', '--releasever', '-x', '--exclude', '--config') -and $i + 1 -lt $W.Count -and -not $W[$i + 1].StartsWith('-')) { $opts.Add($W[$i + 1]); $i++ }; continue }
        if ($null -eq $sub) { $sub = $t; continue }
        if ($sub -eq 'module' -and $pkgs.Count -eq 0 -and $t -in @('enable', 'install', 'reset', 'disable')) { $sub = 'module ' + $t; continue }
        $pkgs.Add($t)
    }
    if ($null -eq $sub) { return }
    $method = 'RUN {0} {1}' -f $Pm, $sub
    $repoNote = ''
    $er = @($opts | Where-Object { $_ -like '--enablerepo*' -or $_ -like '--repo*' }); if ($er.Count -gt 0) { $repoNote = 'リポジトリ指定: ' + ($er -join ' ') }
    switch -Regex ($sub) {
        '^(install|reinstall|groupinstall|localinstall)$' {
            foreach ($p in $pkgs) {
                if ($p -match '\.rpm$' -or $p.Contains('/')) {
                    $pp = $p; if ($p -notmatch '^(https?|ftp)://') { $pp = Join-InvUnixPath $Workdir $p }
                    $hit = $null; foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Paths -contains $pp -or ($pp.IndexOfAny([char[]]'*?') -ge 0 -and ($r.Paths | Where-Object { $_ -like $pp }))) { $hit = $r } }
                    $nm = [System.IO.Path]::GetFileName($pp)
                    $r = New-InvRow ($Common + @{ Category = 'OSパッケージ'; Name = $nm; Method = ($method + ' (ローカル RPM)'); Kind = 'package'; Intent = 'Added'; Note = ('RPM ファイル: ' + $pp) })
                    if ($hit) { $hit.Extra['Intermediate'] = $true; $hit.Extra['InstalledBy'] = $Src }
                    else { $r.Note += ' (ファイルの配置元が見つかりません)' }
                    Set-InvPackageClass $r ($nm -replace '-\d.*$', '')
                    $Stage.Rows.Add($r); continue
                }
                $nm = $p
                $r = New-InvRow ($Common + @{ Category = 'OSパッケージ'; Name = $nm; Method = $method; Kind = 'package'; Intent = 'Added'; Note = $repoNote })
                if ($sub -eq 'groupinstall' -or $p.StartsWith('@')) { $r.Category = 'OSパッケージグループ' }
                Set-InvPackageClass $r $nm
                $Stage.Rows.Add($r)
            }
        }
        '^(update|upgrade|distro-sync|update-minimal)$' {
            if ($pkgs.Count -eq 0) {
                $Stage.Rows.Add((New-InvRow ($Common + @{ Category = 'OSパッケージ更新'; Name = 'インストール済みパッケージの一括更新'; Version = '-'; Method = $method; Kind = 'pkgupdate'; Intent = 'Base' })))
            } else {
                foreach ($p in $pkgs) {
                    $found = $false
                    foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Kind -eq 'package' -and $r.Name -eq $p) { $r.Note = ($r.Note + " $method ($Src) で更新。").Trim(); $found = $true } }
                    if (-not $found) { $Stage.Rows.Add((New-InvRow ($Common + @{ Category = 'OSパッケージ更新'; Name = ('{0} の更新' -f $p); Version = '-'; Method = $method; Kind = 'pkgupdate'; Intent = 'Base' }))) }
                }
            }
        }
        '^(remove|erase|autoremove)$' {
            foreach ($p in $pkgs) { Remove-InvPackage $Stage $Common $p $method $Src }
        }
        '^module (enable|install)$' {
            foreach ($p in $pkgs) { $Stage.Rows.Add((New-InvRow ($Common + @{ Category = 'OSパッケージ (モジュール)'; Name = $p; Method = $method; Kind = 'package'; Intent = 'Added' }))) }
        }
        default { }
    }
}

function Set-InvPackageClass {
    param($Row, [string]$PkgName)
    $mw = Get-InvFirstMatch $PkgName $script:Cfg.MiddlewarePackages
    if ($mw) { $Row.Intent = 'Middleware'; $Row.Category = 'ミドルウェア'; $Row.Extra['Middleware'] = $mw; $Row.Name = '{0} ({1})' -f $mw.Name, $Row.Name }
    $Row.Extra['Package'] = $PkgName
    $Row.RefKeys.Add($PkgName)
    if ($script:Cfg.PackageBinaries.ContainsKey($PkgName)) { foreach ($b in $script:Cfg.PackageBinaries[$PkgName]) { $Row.RefKeys.Add($b) } }
}

function Remove-InvPackage {
    param($Stage, [hashtable]$Common, [string]$Pkg, [string]$Method, [string]$Src)
    $found = $false
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        if ($r.Kind -eq 'package' -and -not $r.Removed -and ($r.Extra['Package'] -eq $Pkg -or $r.Name -eq $Pkg)) { $r.Removed = "$Method ($Src)"; $found = $true }
    }
    if (-not $found) {
        $Stage.Rows.Add((New-InvRow ($Common + @{ Category = 'OSパッケージ削除'; Name = $Pkg; Version = '-'; Method = $Method; Kind = 'pkgremove'; Intent = 'Base'; Note = 'ベースイメージ同梱パッケージの削除と推定' })))
    }
}

function Invoke-InvRpmCommand {
    param($Svc, $Stage, $W, [string]$Src, [hashtable]$Common, [string]$Workdir)
    $mode = ''; $files = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $W.Count; $i++) {
        $t = $W[$i]
        if ($t -match '^-[a-zA-Z]*[iU]' -or $t -in @('--install', '--upgrade', '--freshen', '-F')) { $mode = 'install'; continue }
        if ($t -match '^-[a-zA-Z]*e' -or $t -eq '--erase') { $mode = 'erase'; continue }
        if ($t -eq '--import') { $mode = 'import'; continue }
        if ($t.StartsWith('-')) { continue }
        $files.Add($t)
    }
    if ($mode -eq 'install') {
        foreach ($p in $files) {
            $pp = $p; if ($p -notmatch '^(https?|ftp)://') { $pp = Join-InvUnixPath $Workdir $p }
            foreach ($r in (Get-InvVisibleRows $Stage)) { if ($r.Paths -contains $pp) { $r.Extra['Intermediate'] = $true; $r.Extra['InstalledBy'] = $Src } }
            $nm = [System.IO.Path]::GetFileName($pp)
            $r = New-InvRow ($Common + @{ Category = 'OSパッケージ'; Name = $nm; Method = 'RUN rpm -i/-U'; Kind = 'package'; Intent = 'Added'; Note = ('RPM ファイル: ' + $pp) })
            Set-InvPackageClass $r ($nm -replace '-\d.*$', '')
            $Stage.Rows.Add($r)
        }
    } elseif ($mode -eq 'erase') {
        foreach ($p in $files) { Remove-InvPackage $Stage $Common $p 'RUN rpm -e' $Src }
    }
}

function Get-InvDownloadSpec {
    param($W, [string]$Cmd, [string]$Workdir)
    $url = $null; $out = $null; $remoteName = $false; $dir = $null
    for ($i = 1; $i -lt $W.Count; $i++) {
        $t = $W[$i]
        if ($t -match '^(https?|ftp)://') { if (-not $url) { $url = $t }; continue }
        if ($Cmd -eq 'curl') {
            if ($t -eq '-o' -or $t -eq '--output') { if ($i + 1 -lt $W.Count) { $out = $W[$i + 1]; $i++ }; continue }
            if ($t -match '^--output=(.+)$') { $out = $Matches[1]; continue }
            if ($t -eq '--output-dir') { if ($i + 1 -lt $W.Count) { $dir = $W[$i + 1]; $i++ }; continue }
            if ($t -match '^-[A-Za-z]*o$' -and $i + 1 -lt $W.Count) { $out = $W[$i + 1]; $i++; continue }
            if ($t -match '^-[A-Za-z]*O[A-Za-z]*$' -or $t -eq '--remote-name') { $remoteName = $true; continue }
            if ($t -in @('-H', '--header', '-u', '--user', '-d', '--data', '-X', '--retry', '--connect-timeout', '-m', '--max-time', '-w', '-A', '--cacert')) { $i++; continue }
        } else {
            if ($t -eq '-O' -or $t -eq '--output-document') { if ($i + 1 -lt $W.Count) { $out = $W[$i + 1]; $i++ }; continue }
            if ($t -match '^(-O|--output-document=)(.+)$') { $out = $Matches[2]; continue }
            if ($t -eq '-P' -or $t -eq '--directory-prefix') { if ($i + 1 -lt $W.Count) { $dir = $W[$i + 1]; $i++ }; continue }
            if ($t -match '^-[A-Za-z]*[qcN]+$') { continue }
            $remoteName = $true
        }
    }
    if (-not $url) { return $null }
    if ($out -eq '-' ) { return $null }   # 標準出力 (パイプ先で処理)
    $fname = [System.IO.Path]::GetFileName(([uri]$url).AbsolutePath)
    if (-not $out) {
        if (-not $remoteName -and $Cmd -eq 'curl') { return $null }   # 出力先なし = 標準出力
        $out = $fname; if ($dir) { $out = $dir.TrimEnd('/') + '/' + $fname }
    }
    return [pscustomobject]@{ Url = $url; Dest = (Join-InvUnixPath $Workdir $out); Command = $Cmd }
}

function Invoke-InvExtract {
    param($Svc, $Stage, $W, [string]$Cmd, [string]$Src, [hashtable]$Common, [string]$Workdir, [string]$Script)
    $archive = $null; $dest = $Workdir
    if ($Cmd -eq 'unzip') {
        for ($i = 1; $i -lt $W.Count; $i++) {
            $t = $W[$i]
            if ($t -eq '-d' -and $i + 1 -lt $W.Count) { $dest = Join-InvUnixPath $Workdir $W[$i + 1]; $i++; continue }
            if ($t.StartsWith('-')) { continue }
            if (-not $archive) { $archive = $t }
        }
    } elseif ($Cmd -in @('tar', 'bsdtar')) {
        $isExtract = $false
        for ($i = 1; $i -lt $W.Count; $i++) {
            $t = $W[$i]
            if ($t -match '^-?[a-zA-Z]*x' -and -not $t.StartsWith('--')) { $isExtract = $true; if ($t -match 'f$' -and $i + 1 -lt $W.Count) { $archive = $W[$i + 1]; $i++ }; continue }
            if ($t -eq '--extract' -or $t -eq '-x') { $isExtract = $true; continue }
            if ($t -eq '-f' -or $t -eq '--file') { if ($i + 1 -lt $W.Count) { $archive = $W[$i + 1]; $i++ }; continue }
            if ($t -match '^--file=(.+)$') { $archive = $Matches[1]; continue }
            if ($t -eq '-C' -or $t -eq '--directory') { if ($i + 1 -lt $W.Count) { $dest = Join-InvUnixPath $Workdir $W[$i + 1]; $i++ }; continue }
            if ($t -match '^--directory=(.+)$') { $dest = Join-InvUnixPath $Workdir $Matches[1]; continue }
        }
        if (-not $isExtract) { return }
    } elseif ($Cmd -eq 'jar') {
        if ($W.Count -ge 3 -and $W[1] -match 'x') { $archive = $W[2] } else { return }
    } else { if ($W.Count -ge 2) { $archive = $W[$W.Count - 1] } else { return } }
    if (-not $archive -or $archive -eq '-') { return }
    $ap = Join-InvUnixPath $Workdir $archive
    $hit = $null
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        if ($r.Removed) { continue }
        foreach ($p in $r.Paths) { if ($p -eq $ap -or ($ap.IndexOfAny([char[]]'*?') -ge 0 -and $p -like $ap)) { $hit = $r } }
    }
    $name = [System.IO.Path]::GetFileName($ap)
    if ($hit) { $hit.Extra['Extracted'] = $dest; $hit.Extra['Intermediate'] = $true; $name = [System.IO.Path]::GetFileName($hit.ContainerPath) }
    $mw = Get-InvFirstMatch $name $script:Cfg.MiddlewareArchives
    $tool = $null
    if ($hit -and $hit.Extra.ContainsKey('Tool')) { $tool = $hit.Extra['Tool'] }
    if ($tool -and $tool.InstallMarkers.Count -gt 0) {
        foreach ($mk in $tool.InstallMarkers) { if ($Script.IndexOf($mk, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return } }   # インストーラの行で扱う
    }
    if ($mw) {
        $ver = '不明'; $vm = [regex]::Match($name, $mw.VersionRegex, 'IgnoreCase'); if ($vm.Success) { $ver = $vm.Groups[1].Value + ' (ファイル名から)' }
        $r = New-InvRow ($Common + @{ Category = 'ミドルウェア'; Name = ('{0} (アーカイブ展開)' -f $mw.Name); Version = $ver; Method = ('RUN ' + $Cmd); ContainerPath = $dest; Kind = 'mwinstall'; Intent = 'Middleware'; Note = ('{0} を {1} に展開' -f $name, $dest) })
        $r.Extra['Middleware'] = $mw
        $Stage.Rows.Add($r)
        return
    }
    $cat = 'ソフトウェア (アーカイブ展開)'; $nm = $name
    if ($tool) { $cat = $tool.Category; $nm = $tool.Name }
    $r = New-InvRow ($Common + @{ Category = $cat; Name = ('{0} (展開)' -f $nm); Method = ('RUN ' + $Cmd); ContainerPath = $dest; Kind = 'extracted'; Intent = 'Added'; Note = ('{0} を {1} に展開' -f $name, $dest) })
    if ($tool) { $r.Extra['Tool'] = $tool; foreach ($b in $tool.Binaries) { $r.RefKeys.Add($b) } }
    if (-not $hit) { $r.Note += ' (アーカイブの配置元が見つかりません)' }
    $Stage.Rows.Add($r)
}

function Invoke-InvChmod {
    param($Stage, $W, [string]$Src, [string]$Workdir)
    $recursive = $false; $mode = $null; $paths = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $W.Count; $i++) {
        $t = $W[$i]
        if ($t -eq '-R' -or $t -eq '--recursive') { $recursive = $true; continue }
        if ($t.StartsWith('-') -and -not ($t -match '^-[rwxXst]+$')) { continue }
        if ($null -eq $mode) { $mode = $t; continue }
        $paths.Add((Join-InvUnixPath $Workdir $t))
    }
    if ($null -eq $mode -or -not (Test-InvExecMode $mode)) { return }
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        foreach ($p in $paths) {
            $hit = $false
            foreach ($rp in $r.Paths) {
                if ($rp -eq $p -or ($p.IndexOfAny([char[]]'*?[') -ge 0 -and $rp -like $p) -or ($recursive -and (Test-InvUnderPath $rp $p))) { $hit = $true }
            }
            if ($hit) { $r.Exec = $true; $r.ExecBasis = ('RUN chmod {0} ({1})' -f $mode, $Src) }
        }
    }
}

function Invoke-InvRm {
    param($Stage, $W, [string]$Src, [string]$Workdir)
    $paths = @($W[1..($W.Count - 1)] | Where-Object { -not $_.StartsWith('-') } | ForEach-Object { Join-InvUnixPath $Workdir $_ })
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        if ($r.Removed -or $r.Paths.Count -eq 0) { continue }
        if ($r.Kind -in @('package', 'env', 'base', 'bundle', 'pkgupdate', 'pkgremove')) { continue }
        $left = New-Object System.Collections.Generic.List[string]
        foreach ($rp in $r.Paths) {
            $gone = $false
            foreach ($p in $paths) { if ($p -eq '/') { continue }; if (Test-InvUnderPath $rp $p) { $gone = $true } }
            if (-not $gone) { $left.Add($rp) }
        }
        if ($left.Count -eq 0) { $r.Removed = "RUN rm ($Src)" }
        elseif ($left.Count -lt $r.Paths.Count) { $r.Note = ($r.Note + (' 一部を RUN rm で削除 ({0})。' -f $Src)).Trim(); $r.Paths.Clear(); foreach ($x in $left) { $r.Paths.Add($x) } }
    }
}

function Invoke-InvMoveCopy {
    param($Stage, $W, [string]$Cmd, [string]$Src, [string]$Workdir)
    $args2 = @($W[1..($W.Count - 1)] | Where-Object { -not $_.StartsWith('-') } | ForEach-Object { Join-InvUnixPath $Workdir $_ })
    if ($args2.Count -lt 2) { return }
    $dst = $args2[$args2.Count - 1]; $srcs = $args2[0..($args2.Count - 2)]
    $dstIsDir = ($W[$W.Count - 1].EndsWith('/') -or $srcs.Count -gt 1)
    foreach ($r in (Get-InvVisibleRows $Stage)) {
        if ($r.Removed) { continue }
        $newPaths = New-Object System.Collections.Generic.List[string]
        foreach ($rp in @($r.Paths)) {
            foreach ($s in $srcs) {
                if (Test-InvUnderPath $rp $s) {
                    $base = $s.TrimEnd('/')
                    $rest = $rp.Substring($base.Length)
                    if ($dstIsDir) { $np = Join-InvUnixPath $dst ([System.IO.Path]::GetFileName($base) + $rest) } else { $np = Join-InvUnixPath $dst ($rest.TrimStart('/')) }
                    $newPaths.Add($np)
                    if ($Cmd -eq 'mv') { [void]$r.Paths.Remove($rp) }
                }
            }
        }
        if ($newPaths.Count -gt 0) {
            foreach ($np in $newPaths) { $r.Paths.Add($np) }
            if ($Cmd -eq 'mv') { $r.ContainerPath = $newPaths[0] }
            $r.Note = ($r.Note + (' RUN {0} で {1} へ ({2})。' -f $Cmd, $newPaths[0], $Src)).Trim()
        }
    }
}

# ---------------------------------------------------------------- jboss-cli
function Invoke-InvJbossCli {
    param($Svc, $Stage, $W, [string]$Src, [hashtable]$Common, [string]$Workdir)
    $file = $null; $commands = $null
    for ($i = 1; $i -lt $W.Count; $i++) {
        $t = $W[$i]
        if ($t -match '^--file=(.+)$') { $file = $Matches[1]; continue }
        if ($t -eq '--file' -and $i + 1 -lt $W.Count) { $file = $W[$i + 1]; $i++; continue }
        if ($t -match '^--commands?=(.+)$') { $commands = $Matches[1]; continue }
    }
    if ($file) {
        $fp = Join-InvUnixPath $Workdir $file
        $hit = $false
        foreach ($r in (Get-InvVisibleRows $Stage)) {
            if ($r.Paths -contains $fp -and -not $r.Removed) { $r.Extra['AppliedAt'] = $Src; $r.Refs.Add("jboss-cli.sh --file で適用 ($Src)"); $hit = $true }
        }
        if (-not $hit) {
            $Stage.Rows.Add((New-InvRow ($Common + @{ Category = 'EAP設定(CLI)'; Name = [System.IO.Path]::GetFileName($fp); Method = 'RUN jboss-cli.sh --file'; ContainerPath = $fp; Kind = 'cli'; Missing = $true; Intent = 'Added'; Note = 'jboss-cli.sh で実行する CLI ファイルがイメージ内に見つかりません。' })))
        }
    }
    if ($commands) {
        $ops = @(ConvertFrom-InvCli ($commands -replace ',(?=\s*(/|embed|stop|batch|run-batch|module|data-source|xa-data-source|deploy|reload|:))', "`n"))
        $r = New-InvRow ($Common + @{ Category = 'EAP設定(CLI)'; Name = 'jboss-cli.sh --commands'; Method = 'RUN jboss-cli.sh --commands'; Kind = 'cli'; Intent = 'Added'; Note = (Hide-InvSecretInText $commands) })
        $r.Extra['CliOps'] = $ops; $r.Extra['AppliedAt'] = $Src; $r.Extra['Content'] = $commands
        $Stage.Rows.Add($r)
    }
}

function ConvertFrom-InvCli {
    # jboss-cli スクリプトから、設定を変える操作を取り出す
    param([string]$Text)
    $ops = New-Object System.Collections.Generic.List[object]
    $lines = $Text -split "`r?`n"
    $buf = ''; $no = 0; $startNo = 0
    $embed = $false
    foreach ($l in $lines) {
        $no++
        $t = $l.Trim()
        if ($buf -eq '') { $startNo = $no }
        if ($t.EndsWith('\')) { $buf += $t.Substring(0, $t.Length - 1) + ' '; continue }
        $t = ($buf + $t).Trim(); $buf = ''
        if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
        if ($t -match '^embed-(server|host-controller)') { $embed = $true; continue }
        if ($t -match '^(batch|run-batch|stop-embedded-server|echo|if|end-if|else|try|catch|finally|end-try|set|unset|reload|connect|quit|exit|cd|ls|version|read-attribute|:read|for|done)\b') { continue }
        $kind = ''; $name = ''
        if ($t -match '^module\s+add\b') {
            $kind = 'module-add'
            $mn = [regex]::Match($t, '--name=(\S+)').Groups[1].Value
            $res = [regex]::Match($t, '--resources=(\S+)').Groups[1].Value
            $name = 'module add ' + $mn
            $ops.Add([pscustomobject]@{ Kind = $kind; Name = $name; Module = $mn; Resources = $res; Line = $startNo; Text = (Hide-InvSecretInText $t) }); continue
        }
        if ($t -match '^module\s+remove\b') { $kind = 'module-remove'; $name = $t }
        elseif ($t -match '^(xa-)?data-source\s+(add|remove)\b') { $kind = 'datasource'; $nm = [regex]::Match($t, '--name=(\S+)').Groups[1].Value; $parts = $t -split '\s+'; $name = ('{0} {1} {2}' -f $parts[0], $parts[1], $nm).Trim() }
        elseif ($t -match '^deploy\b') { $kind = 'deploy'; $name = $t }
        elseif ($t -match '^undeploy\b') { $kind = 'undeploy'; $name = $t }
        elseif ($t -match '^patch\s+apply') { $kind = 'patch'; $name = 'patch apply' }
        elseif ($t -match '^(/[^:(]*)?:([\w-]+)') {
            $addr = $Matches[1]; $op = $Matches[2]
            if ($op -in @('read-resource', 'read-attribute', 'read-children-names', 'whoami', 'query')) { continue }
            $kind = 'op'; $name = ('{0}:{1}' -f $addr, $op)
            if ($op -eq 'write-attribute') { $an = [regex]::Match($t, 'name\s*=\s*"?([\w.-]+)').Groups[1].Value; if ($an) { $name += ('(' + $an + ')') } }
        } else { $kind = 'other'; $name = $t }
        $ops.Add([pscustomobject]@{ Kind = $kind; Name = $name; Module = ''; Resources = ''; Line = $startNo; Text = (Hide-InvSecretInText $t) })
    }
    if ($ops.Count -gt 0) { $ops[0] | Add-Member -NotePropertyName Embed -NotePropertyValue $embed -Force }
    foreach ($o in $ops) { $o | Add-Member -NotePropertyName HasEmbed -NotePropertyValue $embed -Force }
    return $ops.ToArray()
}

# ---------------------------------------------------------------- standalone.xml
function ConvertFrom-InvServerConfig {
    param([string]$Text, [string]$Src)
    $info = [pscustomobject]@{ Datasources = @(); Drivers = @(); GlobalModules = @(); Sockets = @(); ScannerDisabled = $false; PlainPasswords = 0; Interfaces = @(); Error = '' }
    try {
        $x = New-Object System.Xml.XmlDocument; $x.XmlResolver = $null; $x.LoadXml($Text)
        foreach ($n in $x.SelectNodes("//*[local-name()='datasource' or local-name()='xa-datasource']")) {
            if ($n.ParentNode.LocalName -ne 'datasources') { continue }
            $url = ''; $u = $n.SelectSingleNode("*[local-name()='connection-url']"); if ($u) { $url = $u.InnerText.Trim() }
            $drv = ''; $d = $n.SelectSingleNode("*[local-name()='driver']"); if ($d) { $drv = $d.InnerText.Trim() }
            $pw = $n.SelectSingleNode(".//*[local-name()='password']")
            $plain = $false; if ($pw -and $pw.InnerText.Trim() -and $pw.InnerText.Trim() -notmatch '^\$\{') { $plain = $true; $info.PlainPasswords++ }
            $info.Datasources += [pscustomobject]@{ Jndi = $n.GetAttribute('jndi-name'); Pool = $n.GetAttribute('pool-name'); Enabled = $n.GetAttribute('enabled'); Url = $url; Driver = $drv; PlainPassword = $plain; Xa = ($n.LocalName -eq 'xa-datasource') }
        }
        foreach ($n in $x.SelectNodes("//*[local-name()='drivers']/*[local-name()='driver']")) { $info.Drivers += [pscustomobject]@{ Name = $n.GetAttribute('name'); Module = $n.GetAttribute('module') } }
        foreach ($n in $x.SelectNodes("//*[local-name()='global-modules']/*[local-name()='module']")) { $info.GlobalModules += $n.GetAttribute('name') }
        foreach ($n in $x.SelectNodes("//*[local-name()='socket-binding']")) {
            $p = $n.GetAttribute('port'); $pm = [regex]::Match($p, '^\$\{[^:}]+:(\d+)\}$'); if ($pm.Success) { $p = $pm.Groups[1].Value }
            if ($p) { $info.Sockets += ('{0}={1}' -f $n.GetAttribute('name'), $p) }
        }
        foreach ($n in $x.SelectNodes("//*[local-name()='deployment-scanner']")) { if ($n.GetAttribute('scan-enabled') -eq 'false') { $info.ScannerDisabled = $true } }
        foreach ($n in $x.SelectNodes("//*[local-name()='interfaces']/*[local-name()='interface']")) {
            $a = $n.SelectSingleNode("*[local-name()='inet-address' or local-name()='any-address' or local-name()='any-ipv4-address']")
            if ($a) { $v = $a.GetAttribute('value'); if ($a.LocalName -ne 'inet-address') { $v = 'any' }; $info.Interfaces += ('{0}={1}' -f $n.GetAttribute('name'), $v) }
        }
    } catch { $info.Error = $_.Exception.Message; Add-InvMessage '警告' $Src ('サーバー設定ファイルを XML として解析できませんでした: {0}' -f $_.Exception.Message) }
    return $info
}
