function Show-SetupReminder {
    $needSubhd = [string]::IsNullOrWhiteSpace($cfg.subhd_cookie)
    $ui.SetupReminderOverlay.Visibility = if ($needSubhd) { 'Visible' } else { 'Collapsed' }
    if ($needSubhd) { [void]$ui.SetupReminderLater.Focus() }
}

function Close-SetupReminder {
    $ui.SetupReminderOverlay.Visibility = 'Collapsed'
    [void]$ui.TabSearch.Focus()
}

$ui.SetupReminderLater.Add_Click({ Close-SetupReminder })
$ui.SetupReminderSubhd.Add_Click({ Close-SetupReminder; Show-CookiePanel })
