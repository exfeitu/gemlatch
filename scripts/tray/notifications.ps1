#requires -Version 5.1
# A per-user identity for an unpackaged tray. Never change PowerShell's own
# registration, Start menu shortcuts, notification preferences or policies.
function New-GemLatchSender([string]$Logo, [string]$AppId='GemLatch.Tray') {
    if (![IO.File]::Exists($Logo)) { throw 'Missing application logo' }
    $logoPath = [IO.Path]::GetFullPath($Logo)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Software\Classes\AppUserModelId\$AppId")
    try {
        $key.SetValue('DisplayName','GemLatch')
        $key.SetValue('IconUri',$logoPath)
        $key.SetValue('IconBackgroundColor','transparent')
    } finally { $key.Dispose() }
    $manager = [Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime]
    [pscustomobject]@{
        Notifier = $manager::CreateToastNotifier($AppId)
        Logo = [Uri]::new($logoPath).AbsoluteUri
    }
}

function New-GemLatchToast([string]$LogoUri, [string]$Title, [string]$Message, [string]$Kind) {
    $status = $Title -eq 'GemLatch'
    if ($status) {
        $Title = if ($Kind -eq 'Warning') { '服务连接异常' } else { '服务状态更新' }
        $Message = $Message -replace '^GemLatch ', '本地网关'
    }
    # The notification center persists text. Reject private endpoints and
    # credential-like strings even if a future caller passes a raw error.
    if ("$Title $Message" -match '(?i)://|/mcp/|[a-z0-9_-]{40,}|(?:token|secret|password|authorization)\s*[:=]') {
        $Title = '服务状态更新'
        $Message = '请在托盘菜单中查看当前状态。'
    }
    $xml = [Windows.Data.Xml.Dom.XmlDocument,Windows.Data.Xml.Dom.XmlDocument,ContentType=WindowsRuntime]::new()
    $xml.LoadXml('<toast duration="short"><visual><binding template="ToastGeneric"><text/><text/><image placement="appLogoOverride" hint-crop="none"/></binding></visual></toast>')
    $lines = $xml.GetElementsByTagName('text')
    $lines.Item(0).InnerText = $Title
    $lines.Item(1).InnerText = $Message
    $xml.GetElementsByTagName('image').Item(0).SetAttribute('src',$LogoUri)
    $toast = [Windows.UI.Notifications.ToastNotification,Windows.UI.Notifications,ContentType=WindowsRuntime]::new($xml)
    $toast.Tag = if ($status) { 'status' } else { 'operation' }
    $toast.Group = 'tray'
    $toast.ExpirationTime = [DateTimeOffset]::Now.AddMinutes(15)
    return $toast
}

function Show-Notice([string]$Title, [string]$Message, [string]$Kind='Info') {
    try {
        if (!$script:Sender) { $script:Sender = New-GemLatchSender $script:Assets.Logo }
        $toast = New-GemLatchToast $script:Sender.Logo $Title $Message $Kind
        $script:Sender.Notifier.Show($toast)
    } catch {
        # Keep monitoring even if Windows notifications are unavailable.
        $script:Sender = $null
        Write-Log 'notification unavailable'
    }
}
