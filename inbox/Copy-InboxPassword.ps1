# Run as the Windows user who provisioned NightSky. Never print the password.
$ErrorActionPreference = 'Stop'
$path = Join-Path $env:LOCALAPPDATA 'NightSky\inbox.xml'
$owner = Import-Clixml -LiteralPath $path
if ($owner.UserName -cne 'hsalpha-code') { throw 'Unexpected inbox account.' }
$password = $owner.GetNetworkCredential().Password
try {
    Set-Clipboard -Value $password
    Write-Host 'Password copied. Paste into https://nightsky-inbox.vercel.app as hsalpha-code within 45 seconds.'
    Start-Sleep -Seconds 45
} finally {
    if ((Get-Clipboard -Raw) -ceq $password) { Set-Clipboard -Value '' }
    $password = $null
}
