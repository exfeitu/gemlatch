#requires -Version 5.1
param([switch]$WindowsIntegration)
$ErrorActionPreference='Stop'
$tray=Join-Path $PSScriptRoot '..\scripts\tray'
. (Join-Path $tray 'notifications.ps1')
$base=Join-Path (Split-Path -Parent $PSScriptRoot) '.runtime'
$dir=Join-Path $base ('notice test & 飞矢 '+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)

function Assert-Notice($Ok,[string]$Label) {
    if (!$Ok) { throw "Failed: $Label" }
}
function Test-WindowsSender($Assets) {
    # Only the opt-in integration test registers a temporary identity. It
    # never touches the running tray, opens a window or shows a banner.
    $id='GemLatch.Test.'+[guid]::NewGuid().ToString('N')
    $path="Software\Classes\AppUserModelId\$id"
    $user=[Microsoft.Win32.Registry]::CurrentUser
    Assert-Notice ($null -eq $user.OpenSubKey($path)) 'temporary ID'
    try {
        $sender=New-GemLatchSender $Assets.Logo $id
        $key=$user.OpenSubKey($path)
        try {
            Assert-Notice ($key.GetValue('DisplayName') -ceq 'GemLatch') 'sender name'
            Assert-Notice ($key.GetValue('IconUri') -ceq $Assets.Logo) 'sender logo'
        } finally { $key.Dispose() }
        $manager=[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime]
        $history=$manager::History
        $toast=New-GemLatchToast $sender.Logo 'GemLatch' 'GemLatch 运行正常 · ngrok 连接中' 'Warning'
        $toast.SuppressPopup=$true
        $sender.Notifier.Show($toast)
        for ($attempt=0; $attempt -lt 30; $attempt++) {
            Start-Sleep -Milliseconds 120
            $items=@($history.GetHistory($id) | Where-Object Tag -eq 'status')
            if ($items.Count) { break }
        }
        Assert-Notice ($items.Count -eq 1) 'Windows notification center delivery'
        [xml]$body=$items[0].Content.GetXml()
        Assert-Notice ($body.toast.visual.binding.image.src -eq $sender.Logo) 'Windows notification image'
        Assert-Notice ($body.toast.visual.binding.text[0] -eq '服务连接异常') 'Windows notification title'
        Write-Output 'Windows accepted silent toast with GemLatch registration and application logo.'
    } finally {
        try { if ($history) { $history.Clear($id) } }
        finally { $user.DeleteSubKey($path,$false) }
    }
    Assert-Notice ($null -eq $user.OpenSubKey($path)) 'registration cleanup'
}
try {
    $script:Sender = [pscustomobject]@{Logo='file:///fixture/logo.png';Notifier=[pscustomobject]@{}}
    $script:Sender.Notifier | Add-Member ScriptMethod Show { param($Toast) $script:sentToast=$Toast }
    Show-Notice 'GemLatch' 'GemLatch 运行正常 · ngrok 连接中' Warning
    Assert-Notice ($script:sentToast.Content.GetXml() -match '服务连接异常') 'tray dispatch'
    foreach ($theme in 'light','dark') {
        $a=& (Join-Path $tray 'render-icons.ps1') -OutDir $dir -AssetsOnly -Theme $theme
        Assert-Notice ($a.States.Count -eq 12) 'state count'
        foreach ($file in $a.States.Values) {
            $icon=[Drawing.Icon]::new($file,16,16)
            $icon.Dispose()
        }
        $ico=[IO.File]::ReadAllBytes($a.Application)
        $png=[IO.File]::ReadAllBytes($a.Logo)
        $entry=6
        while ($entry -lt $ico.Length -and $ico[$entry] -ne 128) { $entry+=16 }
        $len=[BitConverter]::ToInt32($ico,$entry+8)
        $pos=[BitConverter]::ToInt32($ico,$entry+12)
        Assert-Notice ([Convert]::ToBase64String($ico,$pos,$len) -ceq [Convert]::ToBase64String($png)) 'same artwork'
        $again=& (Join-Path $tray 'render-icons.ps1') -OutDir $dir -AssetsOnly -Theme $theme
        Assert-Notice ($again.Logo -eq $a.Logo) 'cache reuse'
        if ($previous) { Assert-Notice ($previous -ne $a.Logo) 'theme identity' }
        $previous=$a.Logo
        $uri=[Uri]::new($a.Logo).AbsoluteUri
        $t=New-GemLatchToast $uri '操作 & 状态' '<已完成>' Info
        [xml]$xml=$t.Content.GetXml()
        Assert-Notice ($xml.toast.visual.binding.text[0] -ceq '操作 & 状态' -and $xml.toast.visual.binding.text[1] -ceq '<已完成>') 'XML escaping'
        Assert-Notice ($xml.toast.visual.binding.image.placement -eq 'appLogoOverride' -and $xml.toast.visual.binding.image.src -ceq $uri) 'logo URL'
        $t=New-GemLatchToast $uri GemLatch 'https://private.invalid/mcp/fixture' Warning
        Assert-Notice ($t.Content.GetXml() -notmatch 'private.invalid|/mcp/') 'private address'
        $t=New-GemLatchToast $uri GemLatch 'GemLatch 运行正常 · ngrok 连接中' Warning
        Assert-Notice ($t.Tag -eq 'status' -and $t.Content.GetXml() -match '服务连接异常') 'status replacement'
    }
    [IO.File]::WriteAllBytes($a.Logo,[byte[]]::new(500))
    $repair=& (Join-Path $tray 'render-icons.ps1') -OutDir $dir -AssetsOnly -Theme dark
    Assert-Notice ([Convert]::ToBase64String([IO.File]::ReadAllBytes($repair.Logo)) -ceq [Convert]::ToBase64String($png)) 'corrupt logo recovery'
    if ($WindowsIntegration) { Test-WindowsSender $a }
    Write-Output 'Both themes, 24 tray variants, 20B PNG/ICO parity, cache, safe toast XML and privacy passed.'
} finally {
    if ((Split-Path -Parent $dir) -eq $base -and (Split-Path -Leaf $dir) -match '^notice test & 飞矢 [a-f0-9]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
