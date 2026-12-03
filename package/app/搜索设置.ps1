function Show-SetupReminder {
    $needAssrt = -not (Test-AssrtConfigured $cfg)
    $ui.SetupReminderOverlay.Visibility = if ($needAssrt) { 'Visible' } else { 'Collapsed' }
    if ($needAssrt) { [void]$ui.SetupReminderLater.Focus() }
}

function Close-SetupReminder {
    $ui.SetupReminderOverlay.Visibility = 'Collapsed'
    [void]$ui.TabSearch.Focus()
}

$ui.SetupReminderLater.Add_Click({ Close-SetupReminder })
$ui.SetupReminderAssrt.Add_Click({ Close-SetupReminder; Show-AssrtPanel })
