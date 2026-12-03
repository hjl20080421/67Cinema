$script:assrtRevision = 0
$script:assrtSiteState = ''

function Get-AssrtSiteLabel {
    switch ($script:assrtSiteState) {
        'ready' { return 'Assrt：连接正常' }
        'login' { return 'Assrt：Token 无效' }
        'limit' { return 'Assrt：请求限速' }
        'connection' { return 'Assrt：暂时不可用' }
    }
    if (Test-AssrtConfigured $cfg) { return 'Assrt：待实际验证' }
    return 'Assrt：未设置'
}

function Update-AssrtUi {
    $ui.BtnAssrt.Content = Get-UiText (Get-AssrtSiteLabel)
    $tone = if ((Test-AssrtConfigured $cfg) -and $script:assrtSiteState -in @('','ready')) { $brushes.accent } else { $brushes.warn }
    $ui.BtnAssrt.Foreground = $tone
    $ui.BtnAssrt.BorderBrush = $tone
    $ui.BtnAssrt.ToolTip = Get-UiText (Get-AssrtSiteLabel)
}

function Update-AssrtSiteState {
    param([string]$Text, [int]$Revision)
    if ($Revision -ne $script:assrtRevision) { return }
    $state = Read-SubtitleSiteState $Text
    if ($state) {
        $script:assrtSiteState = $state
        Update-AssrtUi
    }
}

function Show-AssrtPanel {
    $ui.AssrtHelp.Text = @(
        (Get-UiText (Get-AssrtSiteLabel))
        (Get-UiText '1. 打开 Assrt，注册或登录个人账号。')
        (Get-UiText '2. 在用户面板找到 API 密钥（Token），复制 32 位字母和数字。')
        (Get-UiText '3. 在下方粘贴并保存，再回到字幕设置点「查找字幕」。')
        (Get-UiText 'Token 保存在本机。也可直接使用本地和影片内嵌字幕。')
    ) -join ([Environment]::NewLine * 2)
    $ui.AssrtBox.Clear()
    $ui.AssrtOverlay.Visibility = 'Visible'
    [void]$ui.AssrtBox.Focus()
}

function Close-AssrtPanel {
    $ui.AssrtBox.Clear()
    $ui.AssrtOverlay.Visibility = 'Collapsed'
    Restore-PlayerAfterAssrtPanel
}

function Save-AssrtValue {
    try {
        $script:cfg = Set-AssrtToken -Token $ui.AssrtBox.Password
        $script:assrtRevision++
        $script:assrtSiteState = ''
        Close-AssrtPanel
        Update-AssrtUi
        Set-UiNotice (Get-UiText '已保存个人 Assrt Token') 'success'
    } catch {
        $message = if ($_.Exception.Message -eq 'Assrt Token 格式不正确') { 'Assrt Token 格式不正确' } else { '无法保存字幕站设置' }
        Set-UiNotice (Get-UiText $message) 'warn'
    }
}

$ui.BtnAssrt.Add_Click({ Show-AssrtPanel })
$ui.AssrtSave.Add_Click({ Save-AssrtValue })
$ui.AssrtCancel.Add_Click({ Close-AssrtPanel })
$ui.AssrtOpenSite.Add_Click({ Start-Process 'https://assrt.net/' })
