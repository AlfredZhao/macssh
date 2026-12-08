param(
    [string]$Prefix = (Join-Path $env:LOCALAPPDATA 'Programs\macssh')
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$source = Join-Path $PSScriptRoot 'macssh.ps1'
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
    throw "macssh.ps1 was not found next to install.ps1"
}

New-Item -ItemType Directory -Path $Prefix -Force | Out-Null
Copy-Item -LiteralPath $source -Destination (Join-Path $Prefix 'macssh.ps1') -Force

$launcher = @'
@echo off
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0macssh.ps1" %*
'@
$ascii = New-Object System.Text.ASCIIEncoding
[System.IO.File]::WriteAllText((Join-Path $Prefix 'macssh.cmd'), $launcher, $ascii)

$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$pathEntries = @()
if ($userPath) { $pathEntries = @($userPath.Split(';') | Where-Object { $_ }) }
$alreadyPresent = $false
foreach ($entry in $pathEntries) {
    if ($entry.TrimEnd('\') -ieq $Prefix.TrimEnd('\')) { $alreadyPresent = $true; break }
}
if (-not $alreadyPresent) {
    $newUserPath = if ($userPath) { $userPath.TrimEnd(';') + ';' + $Prefix } else { $Prefix }
    [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
}
if (-not (($env:Path.Split(';') | ForEach-Object { $_.TrimEnd('\') }) -icontains $Prefix.TrimEnd('\'))) {
    $env:Path = $env:Path.TrimEnd(';') + ';' + $Prefix
}

Write-Output "Installed macssh for Windows to $Prefix"
Write-Output 'Run: macssh --version'
Write-Output 'If another PowerShell window is already open, reopen it to refresh PATH.'
