$script:uiLanguage = 'zh-CN'
$script:englishText = @{}
foreach ($property in (([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'desktop-en.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties)) {
    $script:englishText[$property.Name] = $property.Value
}

function Get-UiText {
    param([string]$Text)

    if ($script:uiLanguage -eq 'en' -and $script:englishText.ContainsKey($Text)) {
        return $script:englishText[$Text]
    }
    return $Text
}

function Read-DesktopMarkup {
    param([string]$Path)

    [xml]$markup = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    if ($script:uiLanguage -eq 'en') {
        foreach ($attribute in $markup.SelectNodes('//@*')) {
            if ($attribute.Name -in @('Title','Text','Content','ToolTip','Header','AutomationProperties.Name')) {
                $attribute.Value = Get-UiText $attribute.Value
            }
        }
    }
    return ,$markup
}

function Select-DesktopLanguage {
    param([Windows.Window]$Owner)

    $markup = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="界面语言 / Interface language" Width="410" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" ResizeMode="NoResize"
        Background="#14121A" Foreground="#F6F2E9" FontFamily="Microsoft YaHei UI">
  <StackPanel Margin="27">
    <TextBlock Text="67影院 / 67 Cinema" Foreground="#FFD467" FontSize="21" FontWeight="Bold"/>
    <TextBlock Text="选择界面语言 / Choose a language" FontSize="15" Margin="0,12,0,19"/>
    <UniformGrid Columns="2">
      <Button x:Name="Chinese" Content="简体中文" Tag="zh-CN" Margin="0,0,6,0" Padding="12,9"
              Background="#FFD467" Foreground="#14121A" BorderBrush="#FFD467" FontWeight="SemiBold"/>
      <Button x:Name="English" Content="English" Tag="en" Margin="6,0,0,0" Padding="12,9"
              Background="#FFD467" Foreground="#14121A" BorderBrush="#FFD467" FontWeight="SemiBold"/>
    </UniformGrid>
  </StackPanel>
</Window>
'@
    $dialog = [Windows.Markup.XamlReader]::Parse($markup)
    $icon = Join-Path $PSScriptRoot '品牌67-金色.ico'
    if ([IO.File]::Exists($icon)) { $dialog.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([uri]$icon) }
    if ($Owner) {
        $dialog.Owner = $Owner
        $dialog.ShowInTaskbar = $false
        $dialog.WindowStartupLocation = 'CenterOwner'
    }
    foreach ($name in @('Chinese','English')) {
        $dialog.FindName($name).Add_Click({
            param($sender, $event)
            $window = [Windows.Window]::GetWindow($sender)
            $window.Tag = $sender.Tag
            $window.DialogResult = $true
        })
    }
    if ($dialog.ShowDialog()) { return [string]$dialog.Tag }
}

function Save-DesktopLanguage {
    param([ValidateSet('zh-CN','en')][string]$Language)

    $updated = Load-Config
    $updated | Add-Member -NotePropertyName 'ui_language' -NotePropertyValue $Language -Force
    Save-Config $updated
}
