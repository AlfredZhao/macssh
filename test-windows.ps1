Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectDir = $PSScriptRoot
$macssh = Join-Path $projectDir 'macssh.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('macssh-test-' + [Guid]::NewGuid().ToString('N'))

function Fail-Test {
    param([string]$Message)
    throw "FAIL: $Message"
}

function Run-Macssh {
    param([object[]]$Arguments, [bool]$ExpectFailure = $false)
    $output = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $macssh @Arguments 2>&1)
    $code = $LASTEXITCODE
    if ($ExpectFailure) {
        if ($code -eq 0) { Fail-Test "command unexpectedly succeeded: $Arguments" }
    }
    elseif ($code -ne 0) {
        Fail-Test "command failed ($code): $Arguments`n$($output -join "`n")"
    }
    return ($output -join "`n")
}

try {
    New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
    $env:MACSSH_HOME = Join-Path $testRoot '.ssh'
    $env:MACSSH_CONFIG = Join-Path $env:MACSSH_HOME 'config.d\macssh.conf'
    $env:MACSSH_MAIN_CONFIG = Join-Path $env:MACSSH_HOME 'config'
    $env:MACSSH_TUNNEL_DIR = Join-Path $testRoot 'tunnels'

    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($macssh, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -ne 0) { Fail-Test ($errors | ForEach-Object Message | Out-String) }

    $version = Run-Macssh @('--version')
    if ($version -notmatch '^macssh 0\.5\.0-windows\.2$') { Fail-Test "unexpected version output: $version" }

    Run-Macssh @('add', 'prod', '--host', '10.0.0.8', '--user', 'ubuntu', '--port', '2222',
        '--key', 'C:\Users\tester\.ssh\prod.pem', '--tags', 'production', '--yes') | Out-Null

    $config = [System.IO.File]::ReadAllText($env:MACSSH_CONFIG)
    if ($config -notmatch '(?m)^Host prod$') { Fail-Test 'host was not written' }
    if ($config -notmatch 'HostName "10\.0\.0\.8"') { Fail-Test 'hostname was not written' }
    if ($config -notmatch 'IdentityFile "C:/Users/tester/\.ssh/prod\.pem"') { Fail-Test 'key path was not normalized' }
    if ($config -match 'UseKeychain') { Fail-Test 'Windows config contains macOS UseKeychain' }

    $list = Run-Macssh @('list')
    if ($list -notmatch 'prod' -or $list -notmatch 'production') { Fail-Test 'list omitted host data' }

    Run-Macssh @('add', 'prod', '--host', 'example.com', '--user', 'deploy', '--yes') | Out-Null
    $config = [System.IO.File]::ReadAllText($env:MACSSH_CONFIG)
    if (([regex]::Matches($config, '(?m)^Host prod$')).Count -ne 1) { Fail-Test 'update duplicated the host' }
    if ($config -notmatch 'HostName "example\.com"') { Fail-Test 'update did not replace hostname' }

    Run-Macssh @('add', 'bad name', '--host', 'example.com') $true | Out-Null
    Run-Macssh @('add', 'bad-port', '--host', 'example.com', '--port', '70000') $true | Out-Null

    $help = Run-Macssh @('help')
    if ($help -notmatch 'macssh tunnel' -or $help -notmatch 'macssh put') { Fail-Test 'help is incomplete' }

    Write-Output 'All Windows PowerShell tests passed.'
}
finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
