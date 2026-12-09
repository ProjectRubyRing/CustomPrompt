# InvStatus.ps1 - 各行の「セットアップ状態」「利用可否」「評価 (セキュリティ診断の要否)」の判定と、実機の確認結果の取り込み

function Format-InvRefs {
    param($Row, [int]$Max = 3)
    $refs = @($Row.Refs)
    if ($refs.Count -eq 0) { return '' }
    $s = (@($refs | Select-Object -First $Max) -join '、')
    if ($refs.Count -gt $Max) { $s += (' ほか {0} 件' -f ($refs.Count - $Max)) }
    return $s
}

function Test-InvOnPath {
    param($Row, $Info)
    foreach ($p in $Row.Paths) {
        $i = $p.LastIndexOf('/'); if ($i -lt 0) { continue }
        $dir = $p.Substring(0, $i); if (-not $dir) { $dir = '/' }
        if ($Info.PathDirs -contains $dir) { return $true }
    }
    return $false
}

function Set-InvEval {
    param($Row, [string]$Kind, [string]$Reason)
    $e = $script:Cfg.Evaluation
    switch ($Kind) { 'Required' { $Row.Evaluation = $e.Required } 'NotNeeded' { $Row.Evaluation = $e.NotNeeded } 'Check' { $Row.Evaluation = $e.Check } default { $Row.Evaluation = $e.Info } }
    $Row.EvalReason = $Reason
}

function Resolve-InvRowStatus {
    param($Row, $Svc, $Info)
    $refs = Format-InvRefs $Row
    $refTxt = ''; if ($refs) { $refTxt = ' 使用箇所: ' + $refs }
    # --- 最終イメージに無いもの
    if (-not $Row.InFinal) {
        $Row.State = '最終イメージに含まれない'
        $Row.Usable = '利用不可'
        $Row.UsableBasis = 'ビルド用のステージ (' + $Row.Stage + ') だけにあり、実行用のイメージにはコピーされていない。'
        Set-InvEval $Row 'NotNeeded' 'ビルド時だけ使うもので、ECS で動くコンテナには含まれないため診断対象外。'
        return
    }
    if ($Row.Missing) {
        $Row.State = '実体なし'
        $Row.Usable = '利用不可'
        $Row.UsableBasis = 'コピー元・参照先のファイルが見つからない。' + $Row.Note
        Set-InvEval $Row 'Check' 'Dockerfile では追加しようとしているが実体が無い。ビルドが失敗するか、別の手段で配置されている可能性があるため確認が必要。'
        return
    }
    if ($Row.Removed) {
        if ($Row.Extra.ContainsKey('Overwritten')) {
            $Row.State = '上書き済み'; $Row.Usable = '利用不可'; $Row.UsableBasis = $Row.Removed
            Set-InvEval $Row 'Info' '後の ENV で値が置き換わっているため、この値は使われない。'
            return
        }
        if ($Row.Kind -eq 'cli' -and $Row.Extra.ContainsKey('AppliedAt')) {
            # CLI ファイル自体は消えても、ビルド時に適用した設定変更はサーバー設定に残る
            $Row.State = '適用済み (ビルド時。ファイルは削除済み)'; $Row.Usable = '設定済み'
            $Row.UsableBasis = ('ビルド時に jboss-cli.sh で適用 ({0}) した後、ファイルを削除: {1}' -f $Row.Extra['AppliedAt'], $Row.Removed)
            $ops = @($Row.Extra['CliOps'])
            if ($ops.Count -gt 0) { $Row.Note = ('{0} 件の設定変更: {1}' -f $ops.Count, ((@($ops | Select-Object -First 6 | ForEach-Object { $_.Name }) -join ' / '))) }
            Set-InvEval $Row 'Required' 'EAP の設定を意図的に変更する CLI スクリプト。ファイルは削除されているが、変更内容はサーバー設定に残るため診断対象。'
            return
        }
        $Row.State = '削除済み'
        $Row.Usable = '利用不可'
        $Row.UsableBasis = '後続の命令で削除: ' + $Row.Removed
        Set-InvEval $Row 'NotNeeded' '最終イメージから削除されているため診断対象外。'
        if ($Row.Kind -eq 'mwarchive' -or $Row.Extra.ContainsKey('Intermediate')) { $Row.UsableBasis = 'インストーラ・アーカイブとして使った後に削除: ' + $Row.Removed }
        return
    }
    $Row.State = '導入済み'
    $ev = $script:Cfg.Evaluation
    switch ($Row.Kind) {
        'base' {
            $Row.State = '導入済み (ベース)'; $Row.Usable = '利用可能'; $Row.UsableBasis = '最終イメージのベースイメージ。'
            if ($Row.Intent -eq 'UnknownBase') { Set-InvEval $Row 'Check' '判定ルール (BaseImages) に一致しないベースイメージ。中身 (OS・同梱ソフト) の把握と、診断範囲に含めるかの確認が必要。' }
            else { Set-InvEval $Row 'NotNeeded' ('{0} 提供のベースイメージ。同梱物の脆弱性はベンダーのエラータとイメージ更新で管理するため診断対象外 (イメージのタグ・更新状況の確認は別途必要)。' -f $Row.Extra['Vendor']) }
            if (-not $Row.Extra['Vendor'] -and $Row.Intent -ne 'UnknownBase') { $Row.EvalReason = 'ベンダー提供のベースイメージ。同梱物はベンダーのエラータとイメージ更新で管理するため診断対象外。' }
        }
        'bundle' {
            $Row.State = '導入済み (ベース同梱)'; $Row.Usable = '利用可能'; $Row.UsableBasis = 'ベースイメージに同梱 (判定ルール BaseImages)。'
            if ($Row.Category -eq 'ミドルウェア' -and $Row.Name -like '*EAP*') {
                if ($Info.HasEap -and ($Row.Refs.Count -gt 0 -or (Test-InvStartsEap $Info))) { $Row.UsableBasis += ' 起動コマンドで EAP を起動する。' }
            }
            Set-InvEval $Row 'NotNeeded' 'ベースイメージに同梱されたミドルウェア / OS。ベンダー (Red Hat) のエラータで管理するため診断対象外。'
        }
        'package' {
            $Row.Usable = '利用可能'
            $Row.UsableBasis = 'パッケージマネージャーで導入 (コマンドは /usr/bin 等の標準パスに配置)。' + $refTxt
            if ($Row.Intent -eq 'Middleware') { Set-InvEval $Row 'NotNeeded' ('ミドルウェア本体 ({0})。Red Hat のエラータで管理するため診断対象外。' -f $Row.Extra['Middleware'].Name) }
            else {
                Set-InvEval $Row 'Required' '意図的に追加した OS パッケージ (dnf / microdnf / rpm)。診断対象。'
                if ($Row.Refs.Count -eq 0 -and (Test-InvLike $Row.Extra['Package'] $script:Cfg.DebugTools)) { $Row.Note = ($Row.Note + ' 使用箇所が見つからないデバッグ用ツールです。不要なら削除を検討してください。').Trim() }
            }
        }
        'pkgupdate' { $Row.State = '実行済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時にパッケージを更新。'; Set-InvEval $Row 'Info' '既存パッケージの更新で、新しい構成要素の追加ではない。' }
        'pkgremove' { $Row.State = '削除済み'; $Row.Usable = '利用不可'; $Row.UsableBasis = 'ビルド時にパッケージを削除。'; Set-InvEval $Row 'NotNeeded' 'ベースイメージ同梱パッケージを削除。最終イメージに無いため診断対象外。' }
        'mwupdate' { $Row.State = '適用済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時にミドルウェアを更新。'; Set-InvEval $Row 'NotNeeded' 'ミドルウェア本体の更新 (ベンダー提供)。診断対象外。' }
        'mwinstall' {
            $Row.Usable = '条件付き'; $Row.UsableBasis = 'アーカイブを展開して導入。'
            if (Test-InvStartsEap $Info) { $Row.Usable = '利用可能'; $Row.UsableBasis += ' 起動コマンドから standalone.sh を呼ぶ。' } elseif ($Row.Name -like '*EAP*') { $Row.UsableBasis += ' 起動コマンドに standalone.sh が見つからない。' } else { $Row.Usable = '利用可能' }
            if ($Row.Name -like '*EAP*' -and $Info.JbossHome -and $Info.Env.ContainsKey('JBOSS_HOME')) { $Row.ContainerPath = $Info.JbossHome; $Row.Paths.Clear(); $Row.Paths.Add($Info.JbossHome); $Row.Note = ($Row.Note + (' JBOSS_HOME={0}。' -f $Info.JbossHome)).Trim() }
            Set-InvEval $Row 'NotNeeded' ('ミドルウェア本体 ({0})。ベンダーが提供・保守するため診断対象外。' -f $Row.Extra['Middleware'].Name)
        }
        'mwarchive' {
            if ($Row.Extra.ContainsKey('Extracted')) { $Row.State = '展開済み (アーカイブが残存)'; $Row.Usable = '利用不可'; $Row.UsableBasis = ('{0} に展開済み。アーカイブ自体は使われない。' -f $Row.Extra['Extracted']); Set-InvEval $Row 'Check' 'インストーラが最終イメージに残っている。不要なら削除を検討。' }
            else { $Row.State = 'コピーのみ'; $Row.Usable = '条件付き'; $Row.UsableBasis = '展開・インストールの処理が見つからない。'; Set-InvEval $Row 'Check' 'ミドルウェアのインストーラがコピーだけされている。用途の確認が必要。' }
        }
        'tool' {
            $Row.Usable = '利用可能'
            $Row.UsableBasis = 'インストーラを実行して配置 (' + $(if ($Row.ContainerPath) { $Row.ContainerPath } else { 'インストール先は既定' }) + ')。' + $refTxt
            Set-InvEval $Row 'Required' '意図的に追加したツール。診断対象。'
        }
        { $_ -in @('deploy') } {
            $Row.Usable = '利用可能'; $Row.UsableBasis = 'deployments フォルダに配置 (デプロイメントスキャナーで起動時に自動デプロイ)。'
            if ($Row.Extra.ContainsKey('Exploded')) { $Row.Usable = '条件付き'; $Row.UsableBasis = '展開形式のため .dodeploy マーカーが必要。' }
            if ($Info.ScannerDisabled) { $Row.Usable = '条件付き'; $Row.UsableBasis = '起動時の設定でデプロイメントスキャナーが無効 (scan-enabled=false)。' }
            if ($Row.Extra.ContainsKey('BuildArtifact')) { $Row.UsableBasis += ' ビルドステージの生成物のため、中身は静的には確認できない。' }
            $skip = $false; foreach ($o in $Info.Rows) { if ($o.Kind -eq 'deploymarker' -and $o.ContainerPath -eq ($Row.ContainerPath + '.skipdeploy') -and -not $o.Removed) { $skip = $true } }
            if ($skip) { $Row.Usable = '利用不可'; $Row.UsableBasis = '.skipdeploy マーカーがあり自動デプロイされない。' }
            Set-InvEval $Row 'Required' '意図的に追加したアプリケーション (デプロイメント)。診断対象。'
        }
        'deploymarker' { $Row.Usable = '設定済み'; $Row.UsableBasis = 'デプロイメントスキャナーのマーカーファイル。'; Set-InvEval $Row 'Info' 'マーカーファイル。' }
        'module' {
            $name = $Row.Extra['ModuleName']
            $dir = $Row.ContainerPath.Substring(0, [Math]::Max(0, $Row.ContainerPath.LastIndexOf('/')))
            $missing = @()
            foreach ($res in @($Row.Extra['Resources'])) {
                if (-not $res) { continue }
                $rp = Join-InvUnixPath $dir $res
                $found = $false; foreach ($o in $Info.Rows) { if ($o.InFinal -and -not $o.Removed -and $o.Paths -contains $rp) { $found = $true } }
                if (-not $found) { $missing += $res }
            }
            $jars = @($Row.Extra['Jars'] | ForEach-Object { [System.IO.Path]::GetFileName($_) })
            $jd = $null; foreach ($j in $jars) { foreach ($rule in $script:Cfg.JdbcDrivers) { if ($j -like $rule.Pattern) { $jd = @{ Rule = $rule; Jar = $j } } } }
            if ($jd) { $Row.Category = 'JDBCドライバ'; $vm = [regex]::Match($jd.Jar, $jd.Rule.VersionRegex, 'IgnoreCase'); if ($vm.Success) { $Row.Version = $vm.Groups[1].Value + ' (ファイル名から)' }; $Row.Name = ('{0} ({1})' -f $jd.Rule.Name, $Row.Name) }
            elseif ($jars.Count -gt 0) { $vm = [regex]::Match($jars[0], '-(\d+(?:\.\d+)+[\w.-]*)\.jar$'); if ($vm.Success) { $Row.Version = $vm.Groups[1].Value + ' (ファイル名から)' } }
            if ($jars.Count -gt 0) { $Row.Note = ('リソース: ' + ($jars -join ', ') + ' ' + $Row.Note).Trim() }
            if ($missing.Count -gt 0) { $Row.Usable = '利用不可'; $Row.UsableBasis = ('module.xml の resource-root が見つからない: {0}' -f ($missing -join ', ')) }
            elseif ($Row.Refs.Count -gt 0) { $Row.Usable = '利用可能'; $Row.UsableBasis = 'module.xml とリソースが揃っている。' + $refTxt }
            else { $Row.Usable = '条件付き'; $Row.UsableBasis = 'module.xml とリソースはあるが、参照箇所 (ドライバー定義・グローバルモジュール等) が見つからない。アプリの jboss-deployment-structure.xml から参照される可能性あり。' }
            if (Test-InvLike $name $script:Cfg.EapBundledModules) { Set-InvEval $Row 'Check' ('EAP 同梱モジュールと同じ名前 ({0})。同梱モジュールの上書き・追加の意図を確認。' -f $name) }
            else { Set-InvEval $Row 'Required' '意図的に追加したモジュール (EAP 同梱ではない)。診断対象。' }
        }
        'cli' {
            $ops = @($Row.Extra['CliOps'])
            if ($Row.Extra.ContainsKey('AppliedAt')) {
                $Row.State = '適用済み (ビルド時)'; $Row.Usable = '利用可能'; $Row.UsableBasis = ('ビルド時に jboss-cli.sh で適用 ({0})。' -f $Row.Extra['AppliedAt'])
                $needEmbed = $true; foreach ($o in $ops) { if ($o.HasEmbed) { $needEmbed = $false } }
                if ($Row.Extra.ContainsKey('Content') -and ([string]$Row.Extra['Content']) -match 'embed-server') { $needEmbed = $false }
                if ($ops.Count -gt 0 -and $needEmbed) { $Row.Usable = '条件付き'; $Row.UsableBasis += ' embed-server が無いため、ビルド時 (サーバー停止中) には失敗する可能性がある。' }
            } elseif ($Row.Extra.ContainsKey('RuntimeRef') -or $Row.Extra.ContainsKey('ScriptRef')) { $Row.Usable = '利用可能'; $Row.UsableBasis = '起動時のスクリプト等から実行される。' + $refTxt }
            else { $Row.State = 'コピーのみ'; $Row.Usable = '条件付き'; $Row.UsableBasis = 'コピーされているが、実行している箇所が見つからない。' }
            if ($ops.Count -gt 0) { $Row.Note = ('{0} 件の設定変更: {1}' -f $ops.Count, ((@($ops | Select-Object -First 6 | ForEach-Object { $_.Name }) -join ' / '))) + $(if ($ops.Count -gt 6) { ' …' } else { '' }) }
            Set-InvEval $Row 'Required' 'EAP の設定を意図的に変更する CLI スクリプト。変更内容は診断対象。'
        }
        'serverconfig' {
            $fn = [System.IO.Path]::GetFileName($Row.ContainerPath)
            $inCfgDir = ($Row.ContainerPath -like '*/configuration/*')
            if ($inCfgDir -and $fn -ieq $Info.ActiveConfig) { $Row.Usable = '利用可能'; $Row.UsableBasis = ('起動時に使われるサーバー設定 ({0}: {1})。' -f $(if ($Info.ActiveConfigSrc -eq '既定') { '既定値' } else { '-c 指定' }), $Info.ActiveConfigSrc) }
            elseif ($inCfgDir) { $Row.Usable = '条件付き'; $Row.UsableBasis = ('起動時の設定は {0} ({1}) のため、このファイルは使われない。' -f $Info.ActiveConfig, $Info.ActiveConfigSrc) }
            else { $Row.Usable = '条件付き'; $Row.UsableBasis = 'configuration フォルダ以外に置かれている。' + $refTxt }
            $sc = $Row.Extra['ServerConfig']
            if ($sc) {
                $parts = @()
                if ($sc.Datasources.Count -gt 0) { $parts += ('データソース: ' + (@($sc.Datasources | ForEach-Object { $_.Jndi }) -join ', ')) }
                if ($sc.Drivers.Count -gt 0) { $parts += ('ドライバー: ' + (@($sc.Drivers | ForEach-Object { '{0}({1})' -f $_.Name, $_.Module }) -join ', ')) }
                if ($sc.GlobalModules.Count -gt 0) { $parts += ('グローバルモジュール: ' + ($sc.GlobalModules -join ', ')) }
                if ($sc.Sockets.Count -gt 0) { $parts += ('ポート: ' + ($sc.Sockets -join ', ')) }
                if ($sc.Interfaces.Count -gt 0) { $parts += ('インターフェース: ' + ($sc.Interfaces -join ', ')) }
                $Row.Note = ($parts -join ' / ')
            }
            Set-InvEval $Row 'Required' 'サーバー設定ファイルを意図的に置き換えている。設定内容は診断対象。'
            if ($sc -and $sc.PlainPasswords -gt 0) { Set-InvEval $Row 'Check' ('サーバー設定を置き換えている (診断対象)。平文のパスワードが {0} 件あるため確認が必要。' -f $sc.PlainPasswords) }
        }
        'jvmconf' { Set-InvFileUsable $Row $Info $refTxt '起動スクリプト (standalone.sh) が読み込む JVM 設定。'; Set-InvEval $Row 'Required' 'JVM / EAP の起動設定を意図的に置き換えている。診断対象。' }
        'script' {
            $Row.Usable = '条件付き'
            $how = ''
            if ($Row.Extra.ContainsKey('ExecutedAtBuild')) { $Row.Usable = '利用可能'; $how = ('ビルド時に実行 ({0})。' -f $Row.Extra['ExecutedAtBuild']) }
            if ($Row.Extra.ContainsKey('RuntimeRef')) { $Row.Usable = '利用可能'; $how += '起動コマンド・ヘルスチェック・環境変数から参照。' }
            elseif ($Row.Extra.ContainsKey('ScriptRef')) { $Row.Usable = '利用可能'; $how += '他のスクリプトから参照。' }
            elseif ((Test-InvOnPath $Row $Info) -and $Row.Exec) { $Row.Usable = '利用可能'; $how += 'PATH 上にあり実行権限がある (コマンドとして実行可能)。' }
            if (-not $how) { $how = '実行している箇所が見つからない。' }
            $execTxt = ''
            if ($Row.Exec) { $execTxt = ' 実行権限: ' + $Row.ExecBasis + '。' }
            else {
                $execTxt = ' 実行権限の付与 (chmod / --chmod) が見つからない (Windows からビルドすると 755 になる場合がある)。'
                if ($Row.Extra.ContainsKey('RuntimeRef') -and (Test-InvDirectExec $Row $Info)) { $Row.Usable = '条件付き'; $how += ' 起動コマンドで直接実行しているため実行権限が必要。' }
            }
            if ($Row.Flags.Contains('CRLF')) { $Row.Usable = '条件付き'; $execTxt += ' 改行コードが CRLF のため、/bin/sh で実行すると失敗する可能性がある。' }
            $Row.UsableBasis = ($how + $execTxt + $refTxt).Trim()
            Set-InvEval $Row 'Required' '意図的に追加したスクリプト。診断対象。'
        }
        { $_ -in @('jar', 'download', 'binary', 'extracted', 'archive', 'configfile', 'other', 'files', 'rpm', 'javaagentref') } {
            if ($Row.Extra.ContainsKey('JavaAgent')) {
                $ja = $Row.Extra['JavaAgent']; $var = $ja.Var
                $who = ''; if ($script:Cfg.JavaOptionVariables.ContainsKey($var)) { $who = $script:Cfg.JavaOptionVariables[$var] }
                if ($Row.Kind -eq 'javaagentref') {
                    $Row.State = '参照のみ'; $Row.Usable = '利用不可'; $Row.UsableBasis = ('-javaagent で指定されているが、jar がイメージ内に見つからない ({0})。ベースイメージ同梱・ボリュームで提供される可能性あり。' -f $ja.Where)
                    Set-InvEval $Row 'Check' 'Java エージェントの指定があるが実体を確認できない。'
                    break
                }
                $Row.Usable = '利用可能'; $Row.UsableBasis = ('-javaagent で指定 ({0})。' -f $ja.Where)
                if ($var -eq 'JAVA_OPTS_APPEND' -and -not $Info.OptsAppendHonored) { $Row.Usable = '条件付き'; $Row.UsableBasis += ' JAVA_OPTS_APPEND は Red Hat の EAP / OpenJDK イメージの起動スクリプトが解釈する変数。ベースがそれらのイメージではなく、イメージ内のスクリプトにも JAVA_OPTS_APPEND の処理が見つからないため、standalone.sh から直接起動すると反映されない可能性が高い (実機で java のプロセス引数を確認)。' }
                elseif ($who) { $Row.UsableBasis += (' {0} は {1} が解釈する。' -f $var, $who) }
                Set-InvEval $Row 'Required' '意図的に追加した Java エージェント (JVM 内で動作)。診断対象。'
                break
            }
            if ($Row.Kind -eq 'jar' -and $Row.Category -eq 'JDBCドライバ') { Set-InvFileUsable $Row $Info $refTxt 'JDBC ドライバ。'; Set-InvEval $Row 'Required' '意図的に追加した JDBC ドライバ。診断対象。'; break }
            if ($Row.Kind -eq 'jar' -and $Row.Extra.ContainsKey('OrphanModuleJar')) { $Row.Usable = '条件付き'; $Row.UsableBasis = 'modules 配下の jar だが、対応する module.xml が見つからない。'; Set-InvEval $Row 'Required' '意図的に追加したライブラリ。診断対象。'; break }
            if ($Row.Extra.ContainsKey('Intermediate')) {
                $Row.State = '使用済み (残存)'; $Row.Usable = '利用不可'
                $Row.UsableBasis = 'インストール・展開に使った中間ファイルが最終イメージに残っている。'
                if ($Row.Extra.ContainsKey('Extracted')) { $Row.UsableBasis = ('{0} に展開済み。アーカイブ自体は使われない。' -f $Row.Extra['Extracted']) }
                Set-InvEval $Row 'Check' '中間ファイルが残っている。不要なら削除を検討 (中身は展開後の行で評価)。'
                break
            }
            if ($Row.Kind -eq 'archive' -and $Row.Extra.ContainsKey('Extracted')) { $Row.State = '展開済み'; $Row.Usable = '利用可能'; $Row.UsableBasis = ('ADD で {0} に自動展開。' -f $Row.Extra['Extracted']); Set-InvEval $Row 'Required' '意図的に追加したファイル (展開物)。診断対象。'; break }
            if ($Row.Kind -eq 'extracted') {
                $Row.Usable = '利用可能'; $Row.UsableBasis = ('{0} に展開。' -f $Row.ContainerPath) + $refTxt
                if ($Row.Refs.Count -eq 0) { $Row.Usable = '条件付き'; $Row.UsableBasis = ('{0} に展開。使用箇所が見つからない。' -f $Row.ContainerPath) }
                Set-InvEval $Row 'Required' '意図的に追加したソフトウェア。診断対象。'
                break
            }
            if ($Row.Kind -eq 'binary' -or ($Row.Extra.ContainsKey('Tool') -and $Row.Kind -ne 'jar')) {
                $onPath = Test-InvOnPath $Row $Info
                if ($onPath -and $Row.Exec) { $Row.Usable = '利用可能'; $Row.UsableBasis = 'PATH 上にあり実行権限がある (' + $Row.ExecBasis + ')。' + $refTxt }
                elseif ($onPath) { $Row.Usable = '条件付き'; $Row.UsableBasis = 'PATH 上にあるが、実行権限の付与が見つからない。' + $refTxt }
                elseif ($Row.Refs.Count -gt 0) { $Row.Usable = '利用可能'; $Row.UsableBasis = 'フルパスで参照されている。' + $refTxt }
                else { $Row.Usable = '条件付き'; $Row.UsableBasis = 'PATH 上に無く、使用箇所も見つからない。' }
                Set-InvEval $Row 'Required' '意図的に追加した実行ファイル・ツール。診断対象。'
                break
            }
            if ($Row.Kind -eq 'jar') { Set-InvFileUsable $Row $Info $refTxt 'Java ライブラリ。'; if ($Row.Usable -ne '利用可能') { $Row.UsableBasis += ' クラスパスへの追加 (-cp / モジュール化) が見つからない。' }; Set-InvEval $Row 'Required' '意図的に追加したライブラリ。診断対象。'; break }
            if ($Row.Kind -eq 'rpm') {
                if ($Row.Extra.ContainsKey('InstalledBy')) { $Row.State = '使用済み (残存)'; $Row.Usable = '利用不可'; $Row.UsableBasis = ('RPM としてインストール済み ({0})。ファイル自体は残存。' -f $Row.Extra['InstalledBy']); Set-InvEval $Row 'Check' 'インストール後の RPM ファイルが残っている。' }
                else { $Row.State = 'コピーのみ'; $Row.Usable = '条件付き'; $Row.UsableBasis = 'インストール処理が見つからない。'; Set-InvEval $Row 'Check' 'RPM がコピーだけされている。' }
                break
            }
            Set-InvFileUsable $Row $Info $refTxt ''
            if ($Row.Kind -eq 'files') { Set-InvEval $Row 'Required' '意図的に追加したファイル群。内容の確認が必要なら個別に確認 (まとめて表示)。' }
            else { Set-InvEval $Row 'Required' '意図的に追加したファイル。診断対象。' }
        }
        'cert' { Set-InvFileUsable $Row $Info $refTxt '証明書。'; if ($Row.ContainerPath -like '*/ca-trust/source/anchors/*') { $ok = $false; foreach ($o in $Info.Rows) { if ($o.Kind -eq 'catrust') { $ok = $true } }; if ($ok) { $Row.Usable = '利用可能'; $Row.UsableBasis = 'update-ca-trust で OS の信頼済み CA に登録。' } else { $Row.Usable = '条件付き'; $Row.UsableBasis = 'anchors に置かれているが update-ca-trust の実行が見つからない。' } }; Set-InvEval $Row 'Required' '意図的に追加した証明書 (信頼する CA の追加)。診断対象。' }
        'keystore' { $Row.State = '適用済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時に keytool で証明書ストアを変更。'; Set-InvEval $Row 'Required' 'Java の証明書ストアを意図的に変更。診断対象。' }
        'catrust' { $Row.State = '適用済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時に OS の信頼済み CA を更新。'; Set-InvEval $Row 'Required' '信頼する CA を意図的に変更。診断対象。' }
        'secret' { Set-InvFileUsable $Row $Info $refTxt ''; Set-InvEval $Row 'Check' '鍵・証明書・認証情報らしいファイルがイメージに含まれている。イメージに焼き込んでよいものか確認 (Secrets Manager 等の利用を検討)。' }
        'edit' { $Row.State = '変更済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時にファイルを編集・作成。'
            if ($Row.ContainerPath -match '^/(etc|opt|usr/lib/jvm)/' -or ($Info.JbossHome -and (Test-InvUnderPath $Row.ContainerPath $Info.JbossHome))) { Set-InvEval $Row 'Required' 'OS / ミドルウェアの設定を意図的に変更。変更内容は診断対象。' } else { Set-InvEval $Row 'Info' 'ビルド時のファイル編集。' } }
        'eapuser' { $Row.State = '登録済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'add-user.sh で EAP のユーザーを登録。'; Set-InvEval $Row 'Check' 'EAP の管理 / アプリケーションユーザーをイメージに登録している。パスワードが Dockerfile・イメージに残っていないか確認が必要。' }
        'osuser' { $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時に作成。'; Set-InvEval $Row 'Info' 'OS ユーザー / グループの作成。' }
        'symlink' { $Row.Usable = '設定済み'; $Row.UsableBasis = 'シンボリックリンク (リンク先の行が見つからない)。'; Set-InvEval $Row 'Info' 'リンク先の実体を確認。' }
        'buildtool' { $Row.State = '実行済み (ビルド時)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ビルド時に実行。'; Set-InvEval $Row 'Check' '最終イメージのステージでビルドツールを実行している。ビルドツール・依存ライブラリが最終イメージに残っていないか確認。' }
        'pip' { $Row.Usable = '利用可能'; $Row.UsableBasis = 'pip で導入。' + $refTxt; Set-InvEval $Row 'Required' '意図的に追加した Python パッケージ。診断対象。' }
        'npm' { $Row.Usable = '利用可能'; $Row.UsableBasis = 'npm で導入。' + $refTxt; Set-InvEval $Row 'Required' '意図的に追加した Node.js パッケージ。診断対象。' }
        'env' {
            $Row.State = '設定済み'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'イメージの環境変数 (ECS のタスク定義・compose で上書きされる場合あり)。'
            $val = [string]$Row.Extra['Value']
            if ((Test-InvLike $Row.Name $script:Cfg.SecretNamePatterns) -and $val -and $val -notmatch '^\$') { Set-InvEval $Row 'Check' '機密情報らしい値がイメージの環境変数に直接書かれている。Secrets Manager / SSM パラメータストアの利用を検討。' }
            elseif ($val -match '-agentlib:jdwp|-Xrunjdwp|-Xdebug') { Set-InvEval $Row 'Check' 'リモートデバッグ (JDWP) が有効になる JVM オプション。本番で有効にしてよいか確認。' }
            elseif ($val -match '-javaagent:') { Set-InvEval $Row 'Required' 'Java エージェントを有効にする JVM オプション。対応するエージェントは診断対象。' }
            elseif ($script:Cfg.JavaOptionVariables.ContainsKey($Row.Name)) { Set-InvEval $Row 'Info' ('JVM オプション ({0} が解釈)。' -f $script:Cfg.JavaOptionVariables[$Row.Name]) }
            elseif ($Row.Name -in @('PATH', 'JAVA_HOME', 'JBOSS_HOME', 'LANG', 'TZ', 'HOME')) { Set-InvEval $Row 'Info' '実行環境の基本設定。' }
            else { Set-InvEval $Row 'Info' 'アプリ・実行環境の設定値。' }
        }
        'port' {
            $p = $Row.Extra['Port']
            $Row.State = '宣言済み'
            if ($Row.Extra['Ecs']) { $Row.Usable = '利用可能'; $Row.UsableBasis = 'ECS タスク定義の portMappings に定義。待ち受けるかはサーバー設定次第。' }
            elseif ($Info.HasEcs) { $Row.Usable = '条件付き'; $Row.UsableBasis = 'EXPOSE / compose で宣言されているが、ECS タスク定義の portMappings に無い (awsvpc では外部から到達しない)。' }
            else { $Row.Usable = '条件付き'; $Row.UsableBasis = 'EXPOSE / compose での宣言のみ。ECS ではタスク定義の portMappings で決まる (タスク定義ファイルが見つからないため未確認)。' }
            $sens = $null; if ($script:Cfg.SensitivePorts.ContainsKey($p)) { $sens = $script:Cfg.SensitivePorts[$p] }
            if ($sens) { Set-InvEval $Row 'Check' ('{0} のポート。外部に公開してよいか確認が必要 (公開する場合は診断対象)。' -f $sens) }
            else { Set-InvEval $Row 'Required' '意図的に公開するポート。ポートで待ち受けるサービスは診断対象。' }
        }
        'user' {
            $Row.State = '設定済み'; $Row.Usable = '設定済み'
            $u = $Info.User
            if (-not $u) { $Row.UsableBasis = 'USER 指定なし (ベースイメージの既定ユーザーで実行)。'; if ($Info.BaseRule -and $Info.BaseRule.Name -match 'EAP|OpenJDK') { Set-InvEval $Row 'Info' 'Red Hat の EAP / OpenJDK イメージは既定で一般ユーザー (UID 185) で動く。実機で確認推奨。' } else { Set-InvEval $Row 'Check' '実行ユーザーが明示されていない (UBI の既定は root)。' } }
            elseif ($u -match '^(root|0)(:.*)?$') { $Row.UsableBasis = 'root で実行。'; Set-InvEval $Row 'Check' 'コンテナを root で実行する設定。一般ユーザーでの実行を検討。' }
            else { $Row.UsableBasis = ('{0} で実行。' -f $u); Set-InvEval $Row 'Info' '一般ユーザーで実行 (ECS タスク定義の user で上書きされる場合あり)。' }
        }
        'startcmd' { $Row.State = '設定済み'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'コンテナの起動コマンド (タスク定義の entryPoint / command で上書きされる場合あり)。'; Set-InvEval $Row 'Info' '起動方法。' }
        'healthcheck' {
            $Row.State = '設定済み'; $Row.Usable = '条件付き'
            $Row.UsableBasis = 'ECS はイメージの HEALTHCHECK を使わない (タスク定義の healthCheck が必要)。'
            if ($Info.EcsHealthcheck) { $Row.UsableBasis = 'ECS はイメージの HEALTHCHECK を使わず、タスク定義の healthCheck を使う (タスク定義に定義あり)。' }
            $cmd0 = (Split-InvShellWords $Row.Name); if ($cmd0.Count -gt 0) { $cn = Get-InvCommandName $cmd0[0]; if ($cn -eq 'CMD-SHELL' -and $cmd0.Count -gt 1) { $cn = Get-InvCommandName $cmd0[1] }; $Row.UsableBasis += (' コマンド {0} がイメージに含まれるかは実機で確認。' -f $cn) }
            Set-InvEval $Row 'Info' 'ヘルスチェックの設定。'
        }
        'volume' { $Row.State = '宣言済み'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'VOLUME 宣言。ECS ではタスク定義の volumes / mountPoints で決まる。'; Set-InvEval $Row 'Info' 'データ領域の宣言。' }
        'sidecar' {
            $Row.State = 'ビルド対象外'; $Row.Usable = '不明'; $Row.UsableBasis = 'ビルドしない外部イメージ。中身は静的には確認できない。'
            $bi = $Row.Extra['BaseInfo']
            if ($bi -and -not $bi.Tag) { $Row.Note = 'タグ指定なし (latest)。' }
            Set-InvEval $Row 'Check' '同じタスク・環境で動く別コンテナ (サイドカー等)。診断範囲に含めるか確認が必要。'
        }
        'compose' {
            $Row.State = '設定済み (compose)'; $Row.Usable = '設定済み'
            $Row.UsableBasis = 'docker compose で起動したときの設定。ECS ではタスク定義が使われるため反映されない。'
            Set-InvEval $Row 'Info' 'ローカル実行用の設定。ECS の設定はタスク定義を確認。'
            $k = $Row.Extra['Key']
            if ($k -eq 'environment') { $en = $Row.Extra['EnvName']; $v = [string]$Row.Extra['Value']; if ((Test-InvLike $en $script:Cfg.SecretNamePatterns) -and $v -and $v -notmatch '^\$') { Set-InvEval $Row 'Check' '機密情報らしい値が compose に直接書かれている。' } }
            if ($k -in @('privileged', 'cap_add', 'devices', 'pid') -or ($k -eq 'network_mode' -and $Row.Extra['Value'] -eq 'host')) { Set-InvEval $Row 'Check' '権限を広げる設定。ECS (Fargate) では使えない・挙動が違う場合があるため確認。' }
            if ($k -eq 'secrets' -or $k -eq 'env_file') { if ($Row.Note -like '*見つかりません*') { $Row.Usable = '利用不可'; $Row.UsableBasis = 'ファイルが見つからない。' } }
        }
        'ecs' {
            $Row.State = '設定済み (ECS)'; $Row.Usable = '設定済み'; $Row.UsableBasis = 'ECS タスク定義の設定 (実行時に有効)。'
            Set-InvEval $Row 'Info' 'ECS 実行時の設定。'
            $k = $Row.Extra['Key']
            if ($k -eq 'environment') { $en = $Row.Extra['EnvName']; $v = [string]$Row.Extra['Value']; if ((Test-InvLike $en $script:Cfg.SecretNamePatterns) -and $v) { Set-InvEval $Row 'Check' '機密情報らしい値がタスク定義に平文で書かれている。secrets (valueFrom) の利用を検討。' } }
            if ($k -eq 'privileged' -and $Row.Extra['Value'] -eq 'True') { Set-InvEval $Row 'Check' '特権コンテナ。必要か確認。' }
            if ($k -eq 'cap_add') { Set-InvEval $Row 'Check' 'Linux ケーパビリティの追加。必要か確認。' }
            if ($k -eq 'secrets') { Set-InvEval $Row 'Info' 'Secrets Manager / SSM パラメータストアから注入 (イメージには含まれない)。' }
        }
        default { $Row.Usable = '不明'; $Row.UsableBasis = ''; Set-InvEval $Row 'Check' '判定ルールが無い種類。' }
    }
    if ($Row.Intent -eq 'Middleware' -and $Row.Kind -notin @('package', 'mwinstall', 'mwupdate')) { Set-InvEval $Row 'NotNeeded' 'ミドルウェア本体。ベンダーが提供・保守するため診断対象外。' }
}

function Set-InvFileUsable {
    param($Row, $Info, [string]$RefTxt, [string]$What)
    if ($Row.Refs.Count -gt 0) { $Row.Usable = '利用可能'; $Row.UsableBasis = ($What + ' 参照されている。' + $RefTxt).Trim() }
    else { $Row.Usable = '条件付き'; $Row.UsableBasis = ($What + ' 配置されているが、参照箇所が見つからない (アプリ内部・ライブラリから読まれる可能性あり)。').Trim() }
}

function Test-InvStartsEap {
    param($Info)
    foreach ($r in $Info.Rows) {
        if ($r.Kind -eq 'startcmd' -and $r.Name -match 'standalone\.sh|domain\.sh|openshift-launch|run-java|launch') { return $true }
        if ($r.Kind -eq 'script' -and $r.Extra.ContainsKey('RuntimeRef') -and $r.Extra.ContainsKey('Content') -and ([string]$r.Extra['Content']) -match 'standalone\.sh') { return $true }
    }
    if ($Info.BaseRule -and $Info.BaseRule.Name -match 'EAP') {
        foreach ($r in $Info.Rows) { if ($r.Kind -eq 'startcmd') { return $false } }
        return $true   # Red Hat の EAP イメージの既定の起動コマンド
    }
    return $false
}

function Test-InvDirectExec {
    # 起動コマンドで sh 経由ではなく直接実行しているか
    param($Row, $Info)
    foreach ($r in $Info.Rows) {
        if ($r.Kind -ne 'startcmd') { continue }
        $w = Split-InvShellWords $r.Name
        if ($w.Count -gt 0 -and $Row.Paths -contains $w[0]) { return $true }
    }
    return $false
}

# ---------------------------------------------------------------- 実機の確認結果 (tools/collect-container-facts.sh の出力)
function Import-InvEvidence {
    param([string]$Path)
    $ev = [pscustomobject]@{ Path = $Path; Service = ''; Date = ''; Os = ''; OsVersion = ''; Java = ''; Eap = ''; User = ''
        Rpms = @{}; Cmds = @{}; CmdMiss = @{}; Files = @{}; FileMiss = @{}; Modules = @{}; Deploys = @{}; EnvKeys = @{}; Lines = 0 }
    if (-not [System.IO.File]::Exists($Path)) { throw "実機の確認結果ファイルが見つかりません: $Path" }
    foreach ($l in ((Read-InvTextFile $Path) -split "`r?`n")) {
        $p = $l.Split("`t")
        if ($p.Length -lt 2) { continue }
        $ev.Lines++
        $v1 = $p[1].Trim(); $v2 = ''; if ($p.Length -gt 2) { $v2 = $p[2].Trim() }
        switch ($p[0]) {
            'META' { if ($v1 -eq 'service') { $ev.Service = $v2 } elseif ($v1 -eq 'date') { $ev.Date = $v2 } }
            'OS' { $ev.Os = $v1; $ev.OsVersion = $v2 }
            'JAVA' { $ev.Java = $v1 }
            'EAP' { $ev.Eap = $v1 }
            'USER' { $ev.User = $v1 }
            'RPM' { $ev.Rpms[$v1] = $v2 }
            'CMD' { $ev.Cmds[$v1] = $v2 }
            'CMDMISS' { $ev.CmdMiss[$v1] = $true }
            'FILE' { $ev.Files[$v1] = $v2 }
            'FILEMISS' { $ev.FileMiss[$v1] = $true }
            'MODULE' { $ev.Modules[$v1] = $true }
            'DEPLOY' { $ev.Deploys[$v1] = $true }
            'ENVKEY' { $ev.EnvKeys[$v1] = $true }
            default { }
        }
    }
    if ($ev.Lines -eq 0) { Add-InvMessage '警告' $Path '実機の確認結果に有効な行がありません (タブ区切りの出力をそのまま保存してください)。' }
    return $ev
}

function Set-InvEvidence {
    param($Rows, $Ev, $Baseline, [string]$Service)
    $extra = New-Object System.Collections.Generic.List[object]
    $explicitPkgs = @{}
    foreach ($r in $Rows) {
        if (-not $r.InFinal) { continue }
        switch ($r.Kind) {
            'package' {
                $pn = [string]$r.Extra['Package']; $explicitPkgs[$pn] = $true
                if ($Ev.Rpms.Count -eq 0) { break }
                if ($Ev.Rpms.ContainsKey($pn) -and $r.Removed) {
                    $again = $false; foreach ($o in $Rows) { if ($o -ne $r -and $o.Kind -eq 'package' -and $o.InFinal -and -not $o.Removed -and [string]$o.Extra['Package'] -eq $pn) { $again = $true } }
                    if ($again) { $r.Evidence = '実機に有り (後の命令で再導入されたものと一致)' }
                    else { $r.Evidence = '実機に有り (削除したはずのものが残っている)'; Set-InvEval $r 'Check' '削除したはずのパッケージが実機に残っている。' }
                }
                elseif ($Ev.Rpms.ContainsKey($pn)) { $r.Evidence = '確認済み (rpm ' + $Ev.Rpms[$pn] + ')'; if ($r.Version -eq '不明') { $r.Version = $Ev.Rpms[$pn] + ' (実機)' } }
                elseif (-not $r.Removed) { $r.Evidence = '実機に無し'; $r.Usable = '利用不可'; $r.UsableBasis = '実機の rpm -qa に無い。' + $r.UsableBasis; Set-InvEval $r 'Check' ('ビルド一式では導入しているが実機に無い (イメージがビルド一式と一致していない可能性)。' + $r.EvalReason) }
                else { $r.Evidence = '実機に無し (削除済みと一致)' }
            }
            'bundle' {
                if ($r.Category -eq 'OS' -and $Ev.Os) { $r.Evidence = '確認済み (' + $Ev.Os + ')'; if ($Ev.OsVersion) { $r.Version = $Ev.OsVersion + ' (実機)' } }
                elseif ($r.Name -like '*OpenJDK*' -and $Ev.Java) { $r.Evidence = '確認済み (' + $Ev.Java + ')'; $vm = [regex]::Match($Ev.Java, '"?(\d+(?:\.\d+)+(?:[._+-]\w+)*)"?'); if ($vm.Success) { $r.Version = $vm.Groups[1].Value + ' (実機)' } }
                elseif ($r.Name -like '*EAP*' -and $Ev.Eap) { $r.Evidence = '確認済み (' + $Ev.Eap + ')'; $vm = [regex]::Match($Ev.Eap, '(\d+\.\d+\.\d+[\w.-]*)'); if ($vm.Success) { $r.Version = $vm.Groups[1].Value + ' (実機)' } }
            }
            'mwinstall' { if ($r.Name -like '*EAP*' -and $Ev.Eap) { $r.Evidence = '確認済み (' + $Ev.Eap + ')' } }
            'user' { if ($Ev.User) { $r.Evidence = '確認済み (' + $Ev.User + ')' } }
            'module' {
                $mn = $r.Extra['ModuleName']
                if ($Ev.Modules.Count -gt 0) { if ($Ev.Modules.ContainsKey($mn)) { $r.Evidence = '確認済み' } elseif (-not $r.Removed) { $r.Evidence = '実機に無し'; $r.Usable = '利用不可'; $r.UsableBasis = '実機のモジュール一覧に無い。' + $r.UsableBasis } }
            }
            default {
                $hit = $false; $miss = $false
                foreach ($p in $r.Paths) { if ($Ev.Files.ContainsKey($p)) { $hit = $true; $r.Evidence = '確認済み (' + $Ev.Files[$p] + ')' } elseif ($Ev.FileMiss.ContainsKey($p)) { $miss = $true } }
                foreach ($k in $r.RefKeys) { if ($Ev.Cmds.ContainsKey($k)) { $hit = $true; $r.Evidence = '確認済み (' + $Ev.Cmds[$k] + ')' } elseif ($Ev.CmdMiss.ContainsKey($k)) { $miss = $true } }
                if ($r.Kind -eq 'deploy') { $bn = [System.IO.Path]::GetFileName($r.ContainerPath); if ($Ev.Deploys.ContainsKey($bn)) { $hit = $true; $r.Evidence = '確認済み' } }
                if (-not $hit -and $miss) {
                    if ($r.Removed) { $r.Evidence = '実機に無し (削除済みと一致)' }
                    else {
                        $r.Evidence = '実機に無し'
                        if ($r.Usable -in @('利用可能', '条件付き')) { $r.Usable = '利用不可'; $r.UsableBasis = '実機で見つからない。' + $r.UsableBasis }
                        if ($r.Evaluation -eq $script:Cfg.Evaluation.Required) { Set-InvEval $r 'Check' ('ビルド一式では配置しているが実機に無い (イメージがビルド一式と一致していない可能性)。' + $r.EvalReason) }
                    }
                } elseif ($hit -and $r.Removed) { $r.Evidence = '実機に有り (削除したはずのものが残っている)'; Set-InvEval $r 'Check' '削除したはずのものが実機に残っている。' }
            }
        }
    }
    # 実機にだけある RPM / モジュール / デプロイ
    $lbl = $Service + ' / 実機'
    $src = Get-InvRelativePath $script:InvRoot $Ev.Path
    foreach ($pn in ($Ev.Rpms.Keys | Sort-Object)) {
        if ($explicitPkgs.ContainsKey($pn)) { continue }
        $mw = Get-InvFirstMatch $pn $script:Cfg.MiddlewarePackages
        $r = New-InvRow @{ Service = $Service; Image = $lbl; Name = $pn; Version = ($Ev.Rpms[$pn] + ' (実機)'); Method = 'rpm -qa (実機)'; Source = $src; Kind = 'evrpm'; Evidence = '確認済み'; State = '導入済み'; Usable = '利用可能'; UsableBasis = '実機の rpm -qa にある。' }
        if ($mw) { $r.Category = 'ミドルウェア'; Set-InvEval $r 'NotNeeded' ('ミドルウェア本体 ({0}) の RPM。診断対象外。' -f $mw.Name) }
        elseif ($Baseline -and $Baseline.Rpms.Count -gt 0) {
            if ($Baseline.Rpms.ContainsKey($pn)) { $r.Category = 'OSパッケージ（ベース同梱）'; Set-InvEval $r 'NotNeeded' 'ベースイメージ (ベースライン) にも含まれるパッケージ。ベンダーのエラータで管理するため診断対象外。'; if ($Baseline.Rpms[$pn] -ne $Ev.Rpms[$pn]) { $r.Note = ('ベースラインの版数: {0}' -f $Baseline.Rpms[$pn]) } }
            else { $r.Category = 'OSパッケージ（依存関係で追加）'; Set-InvEval $r 'Required' 'ベースイメージに無く、Dockerfile でも明示していない。明示導入したパッケージの依存として追加されたもの。診断対象。' }
        } else { $r.Category = 'OSパッケージ（実機）'; Set-InvEval $r 'NotNeeded' 'Dockerfile で明示導入していないため、ベースイメージ同梱と推定 (ベースラインを指定すると依存関係で追加されたものと区別できる)。' }
        $extra.Add($r)
    }
    if ($Ev.Modules.Count -gt 0) {
        $known = @{}; foreach ($r in $Rows) { if ($r.Kind -eq 'module') { $known[[string]$r.Extra['ModuleName']] = $true } }
        $bundledCount = 0
        foreach ($mn in ($Ev.Modules.Keys | Sort-Object)) {
            if ($known.ContainsKey($mn)) { continue }
            if ((Test-InvLike $mn $script:Cfg.EapBundledModules) -or ($Baseline -and $Baseline.Modules.ContainsKey($mn))) { $bundledCount++; continue }
            $r = New-InvRow @{ Service = $Service; Image = $lbl; Category = 'EAPモジュール'; Name = ('モジュール ' + $mn); Method = '実機のモジュール一覧'; Source = $src; Kind = 'evmodule'; Evidence = '確認済み'; State = '導入済み'; Usable = '利用可能'; UsableBasis = '実機の modules 配下にある。' }
            Set-InvEval $r 'Check' 'ビルド一式からは配置元が分からないモジュール (EAP 同梱の判定ルールにも一致しない)。'
            $extra.Add($r)
        }
        if ($bundledCount -gt 0) {
            $r = New-InvRow @{ Service = $Service; Image = $lbl; Category = 'EAPモジュール'; Name = ('EAP 同梱モジュール {0} 件' -f $bundledCount); Version = '-'; Method = '実機のモジュール一覧'; Source = $src; Kind = 'evmodule'; Evidence = '確認済み'; State = '導入済み (ベース同梱)'; Usable = '利用可能'; UsableBasis = '同梱モジュールの判定ルール (EapBundledModules) またはベースラインに一致。' }
            Set-InvEval $r 'NotNeeded' 'ミドルウェア (EAP) 同梱のモジュール。診断対象外。'
            $extra.Add($r)
        }
    }
    foreach ($dn in ($Ev.Deploys.Keys | Sort-Object)) {
        $known = $false; foreach ($r in $Rows) { if ($r.Kind -eq 'deploy' -and [System.IO.Path]::GetFileName($r.ContainerPath) -eq $dn) { $known = $true } }
        if ($known -or $dn -match '\.(dodeploy|deployed|isdeploying|failed|skipdeploy|undeployed|pending)$') { continue }
        $r = New-InvRow @{ Service = $Service; Image = $lbl; Category = 'デプロイメント'; Name = $dn; Method = '実機の deployments'; Source = $src; Kind = 'evdeploy'; Evidence = '確認済み'; State = '導入済み'; Usable = '利用可能'; UsableBasis = '実機の deployments にある。' }
        Set-InvEval $r 'Check' 'ビルド一式からは配置元が分からないデプロイメント。'
        $extra.Add($r)
    }
    return , $extra
}
