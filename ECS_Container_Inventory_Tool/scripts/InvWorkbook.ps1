# InvWorkbook.ps1 - 一覧を Excel (COM) に書き出す。モノトーン (黒・グレー・白) のスタイル。
# セルへの書き込みは 2 次元配列で範囲ごとに行い、COM の呼び出し回数を抑える。

$script:InvTheme = @{
    Font = 'Meiryo UI'; Size = 9
    Black = 0; Text = 2434341          # #252525
    HeaderFill = 4210752               # #404040
    Sub = 5855577                      # #595959
    Mid = 8421504                      # #808080
    Rule = 14277081                    # #D9D9D9
    Soft = 15921906                    # #F2F2F2
    Grey = 12566463                    # #BFBFBF
    White = 16777215
}

# 一覧の列: 見出し, プロパティ, 最大幅, 折り返し
$script:InvListColumns = @(
    @('No', 'No', 6, $false), @('サービス', 'Service', 16, $true), @('区分', 'Category', 20, $true), @('名称', 'Name', 44, $true),
    @('バージョン', 'Version', 24, $true), @('セットアップ状態', 'State', 18, $true), @('利用可否', 'Usable', 10, $false), @('診断要否', 'Evaluation', 9, $false),
    @('評価理由', 'EvalReason', 48, $true), @('利用可否の根拠', 'UsableBasis', 52, $true), @('導入方法', 'Method', 26, $true), @('配置先 (コンテナ内)', 'ContainerPath', 40, $true),
    @('定義元 (ファイル:行)', 'Source', 34, $true), @('イメージ / ステージ', 'Image', 30, $true), @('実機確認', 'Evidence', 22, $true), @('備考', 'Note', 52, $true)
)

function New-InvExcelApplication {
    try { $xl = New-Object -ComObject Excel.Application }
    catch { throw "Excel を起動できませんでした。Windows 版の Excel がインストールされているか確認してください (-NoExcel を付けると CSV だけ出力します)。詳細: $($_.Exception.Message)" }
    $xl.Visible = $false; $xl.DisplayAlerts = $false; $xl.ScreenUpdating = $false
    return $xl
}

function Close-InvExcelApplication {
    param($Excel, $Workbook)
    try { if ($null -ne $Workbook) { $Workbook.Close($false) } } catch { Write-Verbose $_.Exception.Message }
    try { if ($null -ne $Excel) { $Excel.Quit() } } catch { Write-Verbose $_.Exception.Message }
    foreach ($o in @($Workbook, $Excel)) {
        if ($null -ne $o -and [System.Runtime.InteropServices.Marshal]::IsComObject($o)) { [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($o) }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
}

function ConvertTo-InvCellText {
    param($Value)
    if ($null -eq $Value) { return '' }
    $s = [string]$Value
    $s = [regex]::Replace($s, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
    if ($s.Length -gt 32000) { $s = $s.Substring(0, 32000) + ' …(省略)' }
    return $s
}

function Get-InvRange { param($Ws, [int]$R1, [int]$C1, [int]$R2, [int]$C2) return $Ws.Range($Ws.Cells.Item($R1, $C1), $Ws.Cells.Item($R2, $C2)) }

function Write-InvBlock {
    # 2 次元配列を書き込む。TextCols (1 始まり) は文字列書式にして数式・日付への変換を防ぐ
    param($Ws, [int]$Row, [int]$Col, [object[]]$Rows, [int]$ColCount, [int[]]$NumberCols = @())
    $n = $Rows.Count
    if ($n -eq 0) { return }
    $arr = New-Object 'object[,]' $n, $ColCount
    for ($i = 0; $i -lt $n; $i++) {
        $r = $Rows[$i]
        for ($j = 0; $j -lt $ColCount; $j++) {
            $v = $null; if ($j -lt $r.Count) { $v = $r[$j] }
            if ($NumberCols -contains ($j + 1) -and ($v -is [int] -or $v -is [double] -or $v -is [long])) { $arr[$i, $j] = $v }
            else { $arr[$i, $j] = ConvertTo-InvCellText $v }
        }
    }
    $rng = Get-InvRange $Ws $Row $Col ($Row + $n - 1) ($Col + $ColCount - 1)
    $rng.NumberFormat = '@'
    foreach ($nc in $NumberCols) { (Get-InvRange $Ws $Row ($Col + $nc - 1) ($Row + $n - 1) ($Col + $nc - 1)).NumberFormat = '0' }
    $rng.Value2 = $arr
}

function Set-InvHeaderStyle {
    param($Range)
    $t = $script:InvTheme
    $Range.Interior.Color = $t.HeaderFill
    $Range.Font.Color = $t.White
    $Range.Font.Bold = $true
    $Range.VerticalAlignment = -4108
    $Range.HorizontalAlignment = -4131
    $Range.WrapText = $true
}

function Set-InvBodyStyle {
    param($Range)
    $t = $script:InvTheme
    $Range.Font.Color = $t.Text
    $Range.VerticalAlignment = -4160
    $b = $Range.Borders.Item(12); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Rule   # 行の間の細い罫線
    $b = $Range.Borders.Item(9); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Mid     # 表の下端
}

function Add-InvValueFormat {
    param($Range, [string]$Value, $Fill, $FontColor, [switch]$Bold)
    $fc = $Range.FormatConditions.Add(1, 3, ('="' + $Value.Replace('"', '""') + '"'))
    if ($null -ne $Fill) { $fc.Interior.Color = $Fill }
    if ($null -ne $FontColor) { $fc.Font.Color = $FontColor }
    if ($Bold) { $fc.Font.Bold = $true }
}

function Set-InvSheetView {
    param($Workbook, $Ws, [int]$SplitRow = 0, [int]$SplitColumn = 0)
    try {
        $Ws.Activate()
        $win = $Workbook.Windows.Item(1)
        $win.DisplayGridlines = $false
        $win.Zoom = 100
        if ($SplitRow -gt 0 -or $SplitColumn -gt 0) { $win.FreezePanes = $false; $win.SplitRow = $SplitRow; $win.SplitColumn = $SplitColumn; $win.FreezePanes = $true }
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-InvColumnWidths {
    # 見出しと値の表示幅から列幅を決める (全角は 2 文字分)
    param([string[]]$Headers, [object[]]$Rows, [int[]]$MaxWidths, [int]$Min = 6)
    $w = @()
    for ($j = 0; $j -lt $Headers.Count; $j++) {
        $m = (Get-InvTextWidth $Headers[$j]) + 2
        foreach ($r in $Rows) { if ($j -lt $r.Count) { $x = (Get-InvTextWidth ([string]$r[$j])) + 2; if ($x -gt $m) { $m = $x } } }
        $cap = 60; if ($j -lt $MaxWidths.Count -and $MaxWidths[$j] -gt 0) { $cap = $MaxWidths[$j] }
        $w += [Math]::Max($Min, [Math]::Min($cap, $m))
    }
    return $w
}

function Write-InvTable {
    # 見出し + 本文の表を書き、モノトーンの書式を当てる。戻り値: 次に使える行
    param($Ws, [int]$Row, [int]$Col, [string[]]$Headers, [object[]]$Rows, [int[]]$WrapCols = @(), [int[]]$NumberCols = @(), [int[]]$CenterCols = @(), [switch]$Filter)
    $cc = $Headers.Count
    Write-InvBlock $Ws $Row $Col @(, $Headers) $cc
    Set-InvHeaderStyle (Get-InvRange $Ws $Row $Col $Row ($Col + $cc - 1))
    foreach ($c in $CenterCols) { $Ws.Cells.Item($Row, $Col + $c - 1).HorizontalAlignment = -4108 }
    $n = $Rows.Count
    if ($n -gt 0) {
        Write-InvBlock $Ws ($Row + 1) $Col $Rows $cc $NumberCols
        $body = Get-InvRange $Ws ($Row + 1) $Col ($Row + $n) ($Col + $cc - 1)
        Set-InvBodyStyle $body
        foreach ($wc in $WrapCols) { (Get-InvRange $Ws ($Row + 1) ($Col + $wc - 1) ($Row + $n) ($Col + $wc - 1)).WrapText = $true }
        foreach ($c in $NumberCols) { (Get-InvRange $Ws ($Row + 1) ($Col + $c - 1) ($Row + $n) ($Col + $c - 1)).HorizontalAlignment = -4152 }
        foreach ($c in $CenterCols) { (Get-InvRange $Ws ($Row + 1) ($Col + $c - 1) ($Row + $n) ($Col + $c - 1)).HorizontalAlignment = -4108 }
    }
    if ($Filter) { [void](Get-InvRange $Ws $Row $Col ([Math]::Max($Row + 1, $Row + $n)) ($Col + $cc - 1)).AutoFilter() }
    return ($Row + [Math]::Max(1, $n) + 1)
}

function Write-InvListSheet {
    param($Wb, $Ws, [object[]]$Rows, [string]$Title)
    $t = $script:InvTheme
    $cols = $script:InvListColumns
    $headers = @($cols | ForEach-Object { $_[0] })
    $data = @()
    foreach ($r in $Rows) {
        $line = @()
        foreach ($c in $cols) { if ($c[1] -eq 'No') { $line += [int]$r.Extra['No'] } else { $line += [string]$r.($c[1]) } }
        $data += , $line
    }
    if ($data.Count -eq 0) { $data = @(, @('', '', '', '(該当なし)')) }
    $wrap = @(); for ($j = 0; $j -lt $cols.Count; $j++) { if ($cols[$j][3]) { $wrap += ($j + 1) } }
    [void](Write-InvTable $Ws 1 1 $headers $data -WrapCols $wrap -NumberCols @(1) -CenterCols @(7, 8) -Filter)
    $widths = Get-InvColumnWidths $headers $data @($cols | ForEach-Object { $_[2] })
    for ($j = 0; $j -lt $widths.Count; $j++) { $Ws.Columns.Item($j + 1).ColumnWidth = $widths[$j] }
    $n = $data.Count
    $ev = $script:Cfg.Evaluation
    # 診断要否 (8 列目) と利用可否 (7 列目) の強調は条件付き書式で範囲ごとに当てる
    $evRange = Get-InvRange $Ws 2 8 ($n + 1) 8
    Add-InvValueFormat $evRange $ev.Required $t.Black $t.White -Bold
    Add-InvValueFormat $evRange $ev.Check $t.Grey $t.Black -Bold
    Add-InvValueFormat $evRange $ev.NotNeeded $null $t.Mid
    Add-InvValueFormat $evRange $ev.Info $null $t.Sub
    $usRange = Get-InvRange $Ws 2 7 ($n + 1) 7
    Add-InvValueFormat $usRange '利用可能' $null $t.Black -Bold
    Add-InvValueFormat $usRange '条件付き' $t.Soft $t.Black
    Add-InvValueFormat $usRange '利用不可' $null $t.Mid
    Add-InvValueFormat $usRange '不明' $t.Soft $t.Sub
    # 最終イメージに無い行・削除済みの行は文字を薄くする
    $stRange = Get-InvRange $Ws 2 6 ($n + 1) 6
    foreach ($s in @('最終イメージに含まれない', '削除済み', '上書き済み', '実体なし')) { Add-InvValueFormat $stRange $s $null $t.Mid }
    (Get-InvRange $Ws 1 1 1 $cols.Count).RowHeight = 30
    try { [void]$Ws.Rows.AutoFit() } catch { Write-Verbose $_.Exception.Message }
    (Get-InvRange $Ws 1 1 1 $cols.Count).RowHeight = 30
    Set-InvSheetView $Wb $Ws 1 4
}

function Write-InvSummarySheet {
    param($Wb, $Ws, $Model, [string]$ConfigPath)
    $t = $script:InvTheme
    $ev = $Model.Evaluation
    $Ws.Cells.Item(1, 1).Value2 = 'ECS コンテナ構成一覧 (ビルド一式の静的解析)'
    $c = $Ws.Cells.Item(1, 1); $c.Font.Size = 16; $c.Font.Bold = $true; $c.Font.Color = $t.Black
    $Ws.Cells.Item(2, 1).Value2 = 'compose・Dockerfile・ECS タスク定義から、コンテナにセットアップされるものを洗い出し、利用可否とセキュリティ診断の要否を判定した一覧です。実行中のコンテナを調べた結果ではありません。'
    $c = $Ws.Cells.Item(2, 1); $c.Font.Color = $t.Sub
    $runtime = @($Model.Rows)
    $info = @(
        @('対象フォルダ', $Model.Root),
        @('compose ファイル', $(if ($Model.ComposeFiles.Count -gt 0) { (@($Model.ComposeFiles | ForEach-Object { Get-InvRelativePath $Model.Root $_ }) -join ', ') } else { '(なし: Dockerfile を個別に解析)' })),
        @('ECS タスク定義', $(if ($Model.TaskDefinitions.Count -gt 0) { (@($Model.TaskDefinitions | ForEach-Object { Get-InvRelativePath $Model.Root $_.File }) -join ', ') } else { '(見つかりません: ポート・ヘルスチェック等の ECS 側の設定は未確認)' })),
        @('実機の確認結果', $(if (@($Model.Services | Where-Object { $_.Evidence }).Count -gt 0) { (@($Model.Services | Where-Object { $_.Evidence } | ForEach-Object { '{0}: {1}' -f $_.Name, $_.Evidence }) -join ', ') } else { '(未取り込み: tools\collect-container-facts.sh の結果を -Evidence で指定すると実機と照合します)' })),
        @('判定ルール', $ConfigPath),
        @('出力日時', $Model.Generated.ToString('yyyy-MM-dd HH:mm:ss')),
        @('ツール', ('ECS Container Inventory Tool ' + $Model.ToolVersion))
    )
    $row = 4
    Write-InvBlock $Ws $row 1 $info 2
    $lab = Get-InvRange $Ws $row 1 ($row + $info.Count - 1) 1; $lab.Font.Bold = $true; $lab.Font.Color = $t.Sub
    $all = Get-InvRange $Ws $row 1 ($row + $info.Count - 1) 2
    $b = $all.Borders.Item(12); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Rule
    $b = $all.Borders.Item(8); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Mid
    $b = $all.Borders.Item(9); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Mid
    $row += $info.Count + 1

    # 評価の件数 (大きな数字)
    $Ws.Cells.Item($row, 1).Value2 = '診断要否の件数'; $c = $Ws.Cells.Item($row, 1); $c.Font.Bold = $true; $c.Font.Size = 11
    $row++
    $evals = @($ev.Required, $ev.Check, $ev.NotNeeded, $ev.Info)
    $counts = @(); foreach ($e in $evals) { $counts += @($runtime | Where-Object { $_.Evaluation -eq $e }).Count }
    $pad = @('', '', '', '', '', '', '', '', '', '')   # 意味の列を C〜M に結合するため、表の幅を 13 列にそろえる
    $hdr = @('診断要否', '件数', '意味') + $pad
    $meaning = @('意図的に追加・変更したもの。セキュリティ診断の対象。', '静的には判断できない、または注意が必要なもの。内容を確認して要否を決める。',
        'ベースイメージ / ミドルウェアに同梱、または最終イメージに含まれないもの。診断対象外。', '構成情報 (環境変数・起動コマンド・compose の設定など)。')
    $data = @(); for ($i = 0; $i -lt 4; $i++) { $data += , (@($evals[$i], $counts[$i], $meaning[$i]) + $pad) }
    $data += , (@('合計', $runtime.Count, '') + $pad)
    $top = $row
    $row = Write-InvTable $Ws $row 1 $hdr $data -NumberCols @(2) -CenterCols @(2)
    $er = Get-InvRange $Ws ($top + 1) 1 ($top + 4) 1
    Add-InvValueFormat $er $ev.Required $t.Black $t.White -Bold
    Add-InvValueFormat $er $ev.Check $t.Grey $t.Black -Bold
    $tot = Get-InvRange $Ws ($top + 5) 1 ($top + 5) 13; $tot.Font.Bold = $true
    $b = $tot.Borders.Item(8); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Black
    $row++

    # サービス
    $Ws.Cells.Item($row, 1).Value2 = 'サービス (コンテナ)'; $c = $Ws.Cells.Item($row, 1); $c.Font.Bold = $true; $c.Font.Size = 11
    $row++
    $hdr = @('サービス', '行数', $ev.Required, $ev.Check, $ev.NotNeeded, $ev.Info, '役割', 'ベースイメージ', 'Dockerfile', '最終ステージ', '実行ユーザー', '起動コマンド', 'ECS タスク定義')
    $data = @()
    foreach ($s in $Model.Services) {
        $data += , @($s.Name, $s.RowCount, (Get-InvCount $s.Counts $ev.Required), (Get-InvCount $s.Counts $ev.Check), (Get-InvCount $s.Counts $ev.NotNeeded), (Get-InvCount $s.Counts $ev.Info),
            $s.Role, $s.BaseImage, $s.Dockerfile, $s.FinalStage, $s.User, (Hide-InvSecretInText $s.Start), $s.TaskDef)
    }
    $svcTop = $row
    $row = Write-InvTable $Ws $row 1 $hdr $data -NumberCols @(2, 3, 4, 5, 6) -CenterCols @(2, 3, 4, 5, 6) -WrapCols @(7, 8, 9, 12, 13)
    $row++

    # 区分 × 診断要否
    $Ws.Cells.Item($row, 1).Value2 = '区分別の件数'; $c = $Ws.Cells.Item($row, 1); $c.Font.Bold = $true; $c.Font.Size = 11
    $row++
    $cats = @($runtime | ForEach-Object { $_.Category } | Select-Object -Unique)
    $cats = @($cats | Sort-Object { $ix = [array]::IndexOf($script:InvCategoryOrder, $_); if ($ix -lt 0) { 900 } else { $ix } })
    $data = @()
    foreach ($cat in $cats) {
        $rs = @($runtime | Where-Object { $_.Category -eq $cat })
        $line = @($cat, $rs.Count); foreach ($e in $evals) { $line += @($rs | Where-Object { $_.Evaluation -eq $e }).Count }
        $line += @($rs | Where-Object { $_.Usable -eq '利用可能' }).Count; $line += @($rs | Where-Object { $_.Usable -eq '条件付き' }).Count; $line += @($rs | Where-Object { $_.Usable -eq '利用不可' }).Count
        $data += , $line
    }
    $catTop = $row
    $row = Write-InvTable $Ws $row 1 @('区分', '計', $ev.Required, $ev.Check, $ev.NotNeeded, $ev.Info, '利用可能', '条件付き', '利用不可') $data -NumberCols @(2, 3, 4, 5, 6, 7, 8, 9) -CenterCols @(2, 3, 4, 5, 6, 7, 8, 9)
    $row++

    # 凡例
    $Ws.Cells.Item($row, 1).Value2 = '判定のしかた'; $c = $Ws.Cells.Item($row, 1); $c.Font.Bold = $true; $c.Font.Size = 11
    $row++
    $legend = @(
        @('セットアップ状態', '導入済み / 削除済み (後の RUN rm・dnf remove) / 最終イメージに含まれない (ビルド用ステージのみ) / 実体なし (COPY 元が無い) / コピーのみ (実行・展開箇所なし) / 上書き済み など。'),
        @('利用可否', '利用可能 = 実体があり、PATH・実行権限・起動コマンド・設定からの参照などで使える根拠がある。条件付き = 実体はあるが使われる根拠が見つからない、または ECS 側の設定次第。利用不可 = 削除・欠落・最終イメージ外。設定済み = 設定値の行。'),
        @('診断要否', 'ベースイメージ・ミドルウェア (UBI / OpenJDK / JBoss EAP) に同梱のものは「不要」。Dockerfile で意図的に追加・変更したもの (パッケージ・ツール・JDBC ドライバ・モジュール・デプロイ・CLI・設定・スクリプト・公開ポート) は「必要」。判断できないもの・注意点があるものは「要確認」。'),
        @('判定ルール', 'config\InventoryRules.psd1 で調整できます (ベースイメージ、ミドルウェア、EAP 同梱モジュール、既知のツール、JDBC ドライバ、注意が必要なポート、機密情報の名前など)。'),
        @('限界', '静的解析のため、ベースイメージの中身・RUN の実行結果・ビルドステージの生成物の中身は確認できません。tools\collect-container-facts.sh を ECS Exec / docker で実行した結果を -Evidence で渡すと「実機確認」列に照合結果が入ります。')
    )
    Write-InvBlock $Ws $row 1 $legend 2
    $lg = Get-InvRange $Ws $row 1 ($row + $legend.Count - 1) 2
    $lg.VerticalAlignment = -4160
    (Get-InvRange $Ws $row 1 ($row + $legend.Count - 1) 1).Font.Bold = $true
    $b = $lg.Borders.Item(12); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Rule
    $b = $lg.Borders.Item(8); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Mid
    $b = $lg.Borders.Item(9); $b.LineStyle = 1; $b.Weight = 2; $b.Color = $t.Mid
    $legendTop = $row
    # 列幅 (表が縦に並ぶので、各列で最も必要な幅に合わせる。説明文の列は折り返す)
    $widths = @(20, 8, 8, 8, 8, 8, 26, 34, 26, 14, 16, 30, 22)
    for ($j = 0; $j -lt $widths.Count; $j++) { $Ws.Columns.Item($j + 1).ColumnWidth = $widths[$j] }
    # 説明文は B〜M を結合して折り返す
    for ($i = 0; $i -lt $legend.Count; $i++) { $m = Get-InvRange $Ws ($legendTop + $i) 2 ($legendTop + $i) 13; [void]$m.Merge(); $m.WrapText = $true; $m.VerticalAlignment = -4160 }
    for ($i = 0; $i -lt $info.Count; $i++) { $m = Get-InvRange $Ws (4 + $i) 2 (4 + $i) 13; [void]$m.Merge(); $m.WrapText = $true }
    $mm = Get-InvRange $Ws 2 1 2 13; [void]$mm.Merge(); $mm.WrapText = $true
    (Get-InvRange $Ws 2 1 2 1).RowHeight = 30
    for ($i = 0; $i -lt 4; $i++) { $m = Get-InvRange $Ws ($top + 1 + $i) 3 ($top + 1 + $i) 13; [void]$m.Merge(); $m.WrapText = $true }
    $m = Get-InvRange $Ws $top 3 $top 13; [void]$m.Merge()
    $m = Get-InvRange $Ws ($top + 5) 3 ($top + 5) 13; [void]$m.Merge()
    # 結合セルは行の高さが自動調整されないため、文字数から高さを決める
    for ($i = 0; $i -lt $legend.Count; $i++) { $lines = [Math]::Ceiling((Get-InvTextWidth $legend[$i][1]) / 190.0); (Get-InvRange $Ws ($legendTop + $i) 1 ($legendTop + $i) 1).RowHeight = [Math]::Max(15, 13.5 * $lines + 3) }
    for ($i = 0; $i -lt $info.Count; $i++) { $lines = [Math]::Ceiling((Get-InvTextWidth ([string]$info[$i][1])) / 190.0); (Get-InvRange $Ws (4 + $i) 1 (4 + $i) 1).RowHeight = [Math]::Max(15, 13.5 * $lines + 3) }
    Set-InvSheetView $Wb $Ws 0 0
}

function Get-InvCount { param($H, [string]$K) if ($H.ContainsKey($K)) { return [int]$H[$K] }; return 0 }

function Write-InvInstructionSheet {
    param($Wb, $Ws, $Model)
    $hdr = @('サービス', 'Dockerfile', '行', 'ステージ', '最終イメージ', '命令', '内容', '解析結果')
    $data = @()
    foreach ($i in $Model.Instructions) { $data += , @($i.Service, $i.Dockerfile, [int]$i.Line, $i.Stage, $(if ($i.InFinal) { '含む' } else { '含まない' }), $i.Keyword, $i.Text, $i.Summary) }
    if ($data.Count -eq 0) { $data = @(, @('(なし)')) }
    [void](Write-InvTable $Ws 1 1 $hdr $data -WrapCols @(2, 7, 8) -NumberCols @(3) -Filter)
    $w = Get-InvColumnWidths $hdr $data @(18, 30, 6, 14, 10, 12, 90, 40)
    for ($j = 0; $j -lt $w.Count; $j++) { $Ws.Columns.Item($j + 1).ColumnWidth = $w[$j] }
    $rg = Get-InvRange $Ws 2 7 ([Math]::Max(2, $data.Count + 1)) 7; $rg.Font.Name = 'Consolas'
    Add-InvValueFormat (Get-InvRange $Ws 2 5 ([Math]::Max(2, $data.Count + 1)) 5) '含まない' $null $script:InvTheme.Mid
    try { [void]$Ws.Rows.AutoFit() } catch { Write-Verbose $_.Exception.Message }
    Set-InvSheetView $Wb $Ws 1 0
}

function Write-InvMessageSheet {
    param($Wb, $Ws, $Model)
    $hdr = @('種別', '場所', '内容')
    $data = @(); foreach ($m in $Model.Messages) { $data += , @($m.Level, $m.Where, $m.Text) }
    if ($data.Count -eq 0) { $data = @(, @('情報', '', '解析時の警告はありません。')) }
    [void](Write-InvTable $Ws 1 1 $hdr $data -WrapCols @(2, 3) -Filter)
    $w = Get-InvColumnWidths $hdr $data @(8, 40, 100)
    for ($j = 0; $j -lt $w.Count; $j++) { $Ws.Columns.Item($j + 1).ColumnWidth = $w[$j] }
    $rg = Get-InvRange $Ws 2 1 ($data.Count + 1) 1
    Add-InvValueFormat $rg 'エラー' $script:InvTheme.Black $script:InvTheme.White -Bold
    Add-InvValueFormat $rg '警告' $script:InvTheme.Grey $script:InvTheme.Black -Bold
    try { [void]$Ws.Rows.AutoFit() } catch { Write-Verbose $_.Exception.Message }
    Set-InvSheetView $Wb $Ws 1 0
}

function Set-InvWorkbookFont {
    param($Workbook)
    foreach ($styleName in @('Normal', '標準')) {
        try { $f = $Workbook.Styles.Item($styleName).Font; $f.Name = $script:InvTheme.Font; $f.Size = $script:InvTheme.Size; return } catch { Write-Verbose $_.Exception.Message }
    }
}

function Export-InvWorkbook {
    param([Parameter(Mandatory = $true)]$Excel, [Parameter(Mandatory = $true)]$Model, [Parameter(Mandatory = $true)][string]$OutputPath, [string]$ConfigPath)
    $Excel.SheetsInNewWorkbook = 1
    $wb = $Excel.Workbooks.Add()
    Set-InvWorkbookFont $wb
    $ev = $Model.Evaluation
    $sheets = @(
        @{ Name = 'サマリ' }, @{ Name = '一覧' }, @{ Name = '診断対象(必要)' }, @{ Name = '要確認' }, @{ Name = 'Dockerfile命令' }, @{ Name = '検出メッセージ' }
    )
    $ws = $wb.Worksheets.Item(1); $ws.Name = $sheets[0].Name
    $list = @($ws)
    for ($i = 1; $i -lt $sheets.Count; $i++) { $n = $wb.Worksheets.Add([System.Reflection.Missing]::Value, $wb.Worksheets.Item($wb.Worksheets.Count)); $n.Name = $sheets[$i].Name; $list += $n }
    Write-InvSummarySheet $wb $list[0] $Model $ConfigPath
    Write-InvListSheet $wb $list[1] @($Model.Rows) '一覧'
    Write-InvListSheet $wb $list[2] @($Model.Rows | Where-Object { $_.Evaluation -eq $ev.Required }) '診断対象'
    Write-InvListSheet $wb $list[3] @($Model.Rows | Where-Object { $_.Evaluation -eq $ev.Check }) '要確認'
    Write-InvInstructionSheet $wb $list[4] $Model
    Write-InvMessageSheet $wb $list[5] $Model
    $list[0].Activate()
    $wb.SaveAs($OutputPath, 51)
    return $wb
}

function Export-InvCsv {
    # 一覧を CSV (UTF-8 BOM 付き、Excel で文字化けしない) で書き出す
    param($Model, [string]$Path)
    $cols = $script:InvListColumns
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine((@($cols | ForEach-Object { '"' + $_[0].Replace('"', '""') + '"' }) -join ','))
    foreach ($r in $Model.Rows) {
        $vals = @(); foreach ($c in $cols) { if ($c[1] -eq 'No') { $v = [string]$r.Extra['No'] } else { $v = [string]$r.($c[1]) }; $vals += ('"' + $v.Replace('"', '""') + '"') }
        [void]$sb.AppendLine(($vals -join ','))
    }
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
}
