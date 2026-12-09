# InvCheckScript.ps1 - 実機 (ECS Exec / docker) で確認するためのシェルスクリプトを、一覧の内容から生成する

function Export-InvCheckScripts {
    param($Model, [string]$OutputDir, [string]$BaseName, [string]$ToolRoot)
    $bodyPath = Join-Path (Join-Path $ToolRoot 'tools') 'collect-container-facts.sh'
    if (-not [System.IO.File]::Exists($bodyPath)) { Write-Warning "見つかりません: $bodyPath"; return @() }
    $body = (Read-InvTextFile $bodyPath).Replace("`r`n", "`n")
    $body = [regex]::Replace($body, '^#![^\n]*\n', '')
    $out = @()
    foreach ($s in $Model.Services) {
        if ($s.Role -notlike '実行コンテナ (ビルドあり)*') { continue }
        $rows = @($Model.Rows | Where-Object { $_.Service -eq $s.Name -and $_.InFinal })
        $paths = New-Object System.Collections.Generic.List[string]
        $cmds = New-Object System.Collections.Generic.List[string]
        foreach ($r in $rows) {
            if ($r.Kind -in @('env', 'compose', 'ecs', 'port', 'user', 'startcmd', 'healthcheck', 'base', 'bundle', 'pkgupdate', 'pkgremove', 'osuser', 'eapuser', 'keystore', 'catrust', 'buildtool')) { continue }
            foreach ($p in $r.Paths) { if ($p -and $p.StartsWith('/') -and $p.IndexOf('$') -lt 0 -and -not $paths.Contains($p) -and $paths.Count -lt 400) { $paths.Add($p) } }
            if ($r.Kind -in @('package', 'tool', 'binary', 'extracted')) { foreach ($k in $r.RefKeys) { if ($k -match '^[\w.+-]+$' -and $k -ne [string]$r.Extra['Package'] -and -not $cmds.Contains($k)) { $cmds.Add($k) } } }
        }
        $safe = ($s.Name -replace '[^\w.-]', '_')
        $file = Join-Path $OutputDir ('check_{0}_{1}.sh' -f $safe, ($BaseName -replace '^ContainerInventory_', ''))
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append("#!/bin/sh`n")
        [void]$sb.Append(("# 生成: ECS Container Inventory Tool {0} / サービス {1}`n" -f $Model.ToolVersion, $s.Name))
        [void]$sb.Append("# このスクリプトをコンテナ内で実行し、出力 (タブ区切り) を facts.tsv などに保存して -Evidence に渡してください。`n")
        [void]$sb.Append(("INV_SERVICE='{0}'`n" -f $s.Name.Replace("'", "'\''")))
        [void]$sb.Append("INV_PATHS='")
        [void]$sb.Append((($paths | ForEach-Object { $_.Replace("'", "'\''") }) -join "`n"))
        [void]$sb.Append("'`n")
        [void]$sb.Append(("INV_CMDS='{0}'`n" -f (($cmds | ForEach-Object { $_ }) -join ' ')))
        [void]$sb.Append($body)
        [System.IO.File]::WriteAllText($file, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
        $out += $file
    }
    return , $out
}
