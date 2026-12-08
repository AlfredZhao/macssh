# macssh - native Windows host manager built on top of OpenSSH.
# Compatible with Windows PowerShell 5.1 (including Windows 10 2016 LTSB).

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Version = '0.5.0-windows.2'
$script:SshHome = if ($env:MACSSH_HOME) { $env:MACSSH_HOME } else { Join-Path $HOME '.ssh' }
$script:ConfigFile = if ($env:MACSSH_CONFIG) { $env:MACSSH_CONFIG } else { Join-Path $script:SshHome 'config.d\macssh.conf' }
$script:MainConfig = if ($env:MACSSH_MAIN_CONFIG) { $env:MACSSH_MAIN_CONFIG } else { Join-Path $script:SshHome 'config' }
$script:TunnelDir = if ($env:MACSSH_TUNNEL_DIR) { $env:MACSSH_TUNNEL_DIR } else { Join-Path $script:SshHome 'macssh-tunnels-windows' }

function Fail-Macssh {
    param([string]$Message)
    [Console]::Error.WriteLine("macssh: {0}", $Message)
    exit 1
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Write-LinesUtf8NoBom {
    param([string]$Path, [string[]]$Lines)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($Path, $Lines, $encoding)
}

function Ensure-Directory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Ensure-Config {
    Ensure-Directory $script:SshHome
    Ensure-Directory (Split-Path -Parent $script:ConfigFile)

    if (-not (Test-Path -LiteralPath $script:ConfigFile)) {
        Write-Utf8NoBom $script:ConfigFile "# Managed by macssh for Windows.`r`n"
    }

    # Match the Bash implementation: only install Include for the default
    # managed config location. Tests and advanced callers can set
    # MACSSH_CONFIG and control ssh configuration themselves.
    if (-not $env:MACSSH_CONFIG) {
        if (-not (Test-Path -LiteralPath $script:MainConfig)) {
            Write-Utf8NoBom $script:MainConfig ''
        }
        $includeLine = 'Include ~/.ssh/config.d/*.conf'
        $mainLines = @(Get-Content -LiteralPath $script:MainConfig -ErrorAction SilentlyContinue)
        if (-not ($mainLines -contains $includeLine)) {
            $text = [System.IO.File]::ReadAllText($script:MainConfig)
            if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`r`n" }
            if ($text.Length -gt 0) { $text += "`r`n" }
            $text += $includeLine + "`r`n"
            Write-Utf8NoBom $script:MainConfig $text
        }
    }
}

function Get-OpenSshCommand {
    param([ValidateSet('ssh.exe', 'scp.exe')][string]$Name)
    $command = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) {
        Fail-Macssh "$Name was not found. Install Win32-OpenSSH and add it to PATH."
    }
    return $command.Source
}

function Assert-Name {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -notmatch '^[A-Za-z0-9._-]+$') {
        Fail-Macssh 'host name may contain only letters, numbers, dot, underscore, and dash'
    }
}

function Assert-SingleLine {
    param([string]$Label, [AllowEmptyString()][string]$Value)
    if ($Value -match "[`r`n]") { Fail-Macssh "$Label must be a single line" }
}

function Assert-Port {
    param([string]$Port)
    $number = 0
    if (-not [int]::TryParse($Port, [ref]$number) -or $number -lt 1 -or $number -gt 65535) {
        Fail-Macssh 'port must be between 1 and 65535'
    }
}

function Assert-IPv4 {
    param([string]$Address)
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed) -or
        $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        Fail-Macssh 'bind address must be an IPv4 address'
    }
}

function Quote-SshValue {
    param([AllowEmptyString()][string]$Value)
    return '"' + $Value.Replace('\', '\\').Replace('"', '\"') + '"'
}

function Unquote-SshValue {
    param([AllowEmptyString()][string]$Value)
    $result = $Value.Trim()
    if ($result.Length -ge 2 -and $result[0] -eq '"' -and $result[$result.Length - 1] -eq '"') {
        $result = $result.Substring(1, $result.Length - 2)
    }
    return $result.Replace('\"', '"').Replace('\\', '\')
}

function Normalize-KeyPath {
    param([AllowEmptyString()][string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    return $Path.Replace('\', '/')
}

function New-HostRecord {
    param([string]$Name)
    return [PSCustomObject]@{
        Name = $Name
        HostName = ''
        User = ''
        Port = '22'
        Key = ''
        Jump = ''
        Tags = ''
    }
}

function Get-HostRecords {
    Ensure-Config
    $records = @()
    $current = $null
    foreach ($line in @(Get-Content -LiteralPath $script:ConfigFile)) {
        if ($line -match '^\s*Host\s+(\S+)\s*$') {
            if ($null -ne $current) { $records += $current }
            $current = New-HostRecord $Matches[1]
            continue
        }
        if ($null -eq $current) { continue }
        if ($line -match '^\s*#\s*Tags:\s*(.*)$') { $current.Tags = $Matches[1]; continue }
        if ($line -notmatch '^\s*(\S+)\s+(.+?)\s*$') { continue }
        $key = $Matches[1]
        $value = Unquote-SshValue $Matches[2]
        switch -CaseSensitive ($key) {
            'HostName' { $current.HostName = $value }
            'User' { $current.User = $value }
            'Port' { $current.Port = $value }
            'IdentityFile' { $current.Key = $value }
            'ProxyJump' { $current.Jump = $value }
        }
    }
    if ($null -ne $current) { $records += $current }
    return $records
}

function Get-HostRecord {
    param([string]$Name)
    foreach ($record in @(Get-HostRecords)) {
        if ($record.Name -ceq $Name) { return $record }
    }
    return $null
}

function Remove-HostBlock {
    param([string]$Name)
    Ensure-Config
    $output = @()
    $skipping = $false
    foreach ($line in @(Get-Content -LiteralPath $script:ConfigFile)) {
        if ($line -match '^\s*Host\s+(\S+)\s*$') {
            $skipping = ($Matches[1] -ceq $Name)
        }
        if (-not $skipping) { $output += $line }
    }
    while ($output.Count -gt 0 -and [string]::IsNullOrWhiteSpace($output[$output.Count - 1])) {
        if ($output.Count -eq 1) { $output = @(); break }
        $output = $output[0..($output.Count - 2)]
    }
    Write-LinesUtf8NoBom $script:ConfigFile $output
}

function Save-HostRecord {
    param($Record)
    Remove-HostBlock $Record.Name
    $lines = @(Get-Content -LiteralPath $script:ConfigFile)
    while ($lines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($lines[$lines.Count - 1])) {
        if ($lines.Count -eq 1) { $lines = @(); break }
        $lines = $lines[0..($lines.Count - 2)]
    }
    if ($lines.Count -gt 0) { $lines += '' }
    $lines += 'Host ' + $Record.Name
    $lines += '    HostName ' + (Quote-SshValue $Record.HostName)
    if ($Record.User) { $lines += '    User ' + (Quote-SshValue $Record.User) }
    $lines += '    Port ' + $Record.Port
    if ($Record.Key) {
        $lines += '    IdentityFile ' + (Quote-SshValue (Normalize-KeyPath $Record.Key))
        $lines += '    IdentitiesOnly yes'
    }
    if ($Record.Jump) { $lines += '    ProxyJump ' + (Quote-SshValue $Record.Jump) }
    $lines += '    ServerAliveInterval 30'
    $lines += '    ServerAliveCountMax 3'
    if ($Record.Tags) { $lines += '    # Tags: ' + $Record.Tags }
    Write-LinesUtf8NoBom $script:ConfigFile $lines
}

function Read-Default {
    param([string]$Label, [AllowEmptyString()][string]$DefaultValue)
    $prompt = if ($DefaultValue) { "{0} [{1}]" -f $Label, $DefaultValue } else { $Label }
    $answer = Read-Host $prompt
    if ([string]::IsNullOrEmpty($answer)) { return $DefaultValue }
    return $answer
}

function Resolve-HostName {
    param([AllowEmptyString()][string]$Name)
    if (-not $Name) {
        $records = @(Get-HostRecords)
        if ($records.Count -eq 0) { Fail-Macssh 'no hosts configured; run: macssh add' }
        for ($i = 0; $i -lt $records.Count; $i++) {
            [Console]::Error.WriteLine('{0,3}) {1}', $i + 1, $records[$i].Name)
        }
        $choiceText = Read-Host 'Select host'
        $choice = 0
        if (-not [int]::TryParse($choiceText, [ref]$choice) -or $choice -lt 1 -or $choice -gt $records.Count) {
            Fail-Macssh 'invalid selection'
        }
        $Name = $records[$choice - 1].Name
    }
    Assert-Name $Name
    if ($null -eq (Get-HostRecord $Name)) { Fail-Macssh "unknown host: $Name" }
    return $Name
}

function Show-Usage {
    @'
Usage:
  macssh                         Select and connect to a host
  macssh add [name] [options]    Add or update a host
  macssh list                    List managed hosts
  macssh connect [name]          Connect to a host
  macssh tunnel [start] <name> <remote-port> [--local LOCAL_PORT] [--bind ADDRESS]
  macssh tunnel list             List active tunnels
  macssh tunnel stop <name> <local-port>
  macssh tunnel stop --all       Stop all managed tunnels
  macssh test <name>             Test key/agent authentication
  macssh put <name> <local> [remote]
  macssh get <name> <remote> [local]
  macssh edit <name>             Edit a host interactively
  macssh remove <name>           Remove a host
  macssh config                  Open the managed SSH config
  macssh path                    Print the managed SSH config path

Add options:
  --host HOST     Hostname or IP address
  --user USER     SSH username
  --port PORT     SSH port (default: 22)
  --key PATH      Identity file path
  --jump HOST     ProxyJump host alias
  --tags TEXT     Comma-separated tags or a note
  --yes           Replace an existing host without confirmation

Tunnel options:
  --local PORT    Local port (default: same as remote port)
  --bind ADDRESS  Local IPv4 address to listen on (default: 127.0.0.1)
  --compress      Enable SSH compression

Windows notes:
  Background tunnels require key or ssh-agent authentication.
  Session recording with --log is not supported by the native Windows build.
'@ | Write-Output
}

function Run-Add {
    param([object[]]$Arguments, [bool]$ForceInteractive = $false)
    Ensure-Config
    $name = ''
    $hostNameValue = ''
    $userName = ''
    $port = '22'
    $keyPath = ''
    $jumpName = ''
    $tags = ''
    $assumeYes = $false
    $interactive = $ForceInteractive
    $provided = @{}

    $index = 0
    if ($Arguments.Count -gt 0 -and -not ([string]$Arguments[0]).StartsWith('-')) {
        $name = [string]$Arguments[0]
        $index = 1
    }
    while ($index -lt $Arguments.Count) {
        $option = [string]$Arguments[$index]
        switch ($option) {
            '--yes' { $assumeYes = $true; $index++; continue }
            '-yes' { $assumeYes = $true; $index++; continue }
            '--interactive' { $interactive = $true; $index++; continue }
            '-interactive' { $interactive = $true; $index++; continue }
            { $_ -in @('--host','-host','--user','-user','--port','-port','--key','-key','--jump','-jump','--tags','-tags') } {
                if ($index + 1 -ge $Arguments.Count) { Fail-Macssh "$option requires a value" }
                $value = [string]$Arguments[$index + 1]
                switch -Wildcard ($option.TrimStart('-')) {
                    'host' { $hostNameValue = $value; $provided.HostName = $true }
                    'user' { $userName = $value; $provided.User = $true }
                    'port' { $port = $value; $provided.Port = $true }
                    'key' { $keyPath = $value; $provided.Key = $true }
                    'jump' { $jumpName = $value; $provided.Jump = $true }
                    'tags' { $tags = $value; $provided.Tags = $true }
                }
                $index += 2
                continue
            }
            default { Fail-Macssh "unknown option: $option" }
        }
    }

    if (-not $name) { $name = Read-Default 'Name' ''; $interactive = $true }
    Assert-Name $name
    $existing = Get-HostRecord $name
    if ($null -ne $existing) {
        if (-not $provided.ContainsKey('HostName')) { $hostNameValue = $existing.HostName }
        if (-not $provided.ContainsKey('User')) { $userName = $existing.User }
        if (-not $provided.ContainsKey('Port')) { $port = $existing.Port }
        if (-not $provided.ContainsKey('Key')) { $keyPath = $existing.Key }
        if (-not $provided.ContainsKey('Jump')) { $jumpName = $existing.Jump }
        if (-not $provided.ContainsKey('Tags')) { $tags = $existing.Tags }
        if (-not $assumeYes -and -not $interactive) {
            $reply = Read-Host "Host '$name' exists. Replace it? [y/N]"
            if ($reply -notmatch '^(y|yes)$') { Fail-Macssh 'cancelled' }
        }
    }

    if (-not $hostNameValue) { $hostNameValue = Read-Default 'Hostname or IP' ''; $interactive = $true }
    if ($interactive) {
        if ($ForceInteractive) { $hostNameValue = Read-Default 'Hostname or IP' $hostNameValue }
        $userName = Read-Default 'User' $userName
        $port = Read-Default 'Port' $port
        $keyPath = Read-Default 'Private key path (optional)' $keyPath
        $jumpName = Read-Default 'ProxyJump host (optional)' $jumpName
        $tags = Read-Default 'Tags/note (optional)' $tags
    }
    if (-not $hostNameValue) { Fail-Macssh 'hostname is required' }
    Assert-Port $port
    Assert-SingleLine 'hostname' $hostNameValue
    Assert-SingleLine 'user' $userName
    Assert-SingleLine 'key' $keyPath
    Assert-SingleLine 'jump' $jumpName
    Assert-SingleLine 'tags' $tags

    $record = New-HostRecord $name
    $record.HostName = $hostNameValue
    $record.User = $userName
    $record.Port = $port
    $record.Key = $keyPath
    $record.Jump = $jumpName
    $record.Tags = $tags
    Save-HostRecord $record
    Write-Output "Saved '$name'. Connect with: macssh connect $name"
}

function Run-List {
    param([object[]]$Arguments)
    if ($Arguments.Count -ne 0) { Fail-Macssh 'usage: macssh list' }
    Write-Output ([string]::Format('{0,-22} {1,-28} {2,-16} {3,-6} {4}', 'NAME', 'HOST', 'USER', 'PORT', 'TAGS'))
    foreach ($record in @(Get-HostRecords)) {
        Write-Output ([string]::Format('{0,-22} {1,-28} {2,-16} {3,-6} {4}',
            $record.Name, $record.HostName, $record.User, $record.Port, $record.Tags))
    }
}

function Run-Connect {
    param([object[]]$Arguments)
    $name = ''
    foreach ($argument in $Arguments) {
        if ($argument -eq '--log' -or $argument -eq '-log') {
            Fail-Macssh '--log is not supported by the native Windows build; connect without --log'
        }
        if (([string]$argument).StartsWith('-')) { Fail-Macssh "unknown option: $argument" }
        if ($name) { Fail-Macssh 'usage: macssh connect [name]' }
        $name = [string]$argument
    }
    $name = Resolve-HostName $name
    $ssh = Get-OpenSshCommand 'ssh.exe'
    # Main's output is collected below so that command output and the numeric
    # exit code can be separated. Invoking ssh directly here would therefore
    # capture its stdout, preventing it from seeing a normal interactive
    # console and hiding the remote prompt until ssh exits. Start it with the
    # current console handles instead.
    $process = Start-Process -FilePath $ssh -ArgumentList @($name) -NoNewWindow -Wait -PassThru
    return [int]$process.ExitCode
}

function Run-Test {
    param([object[]]$Arguments)
    if ($Arguments.Count -ne 1) { Fail-Macssh 'test requires a host name' }
    $name = Resolve-HostName ([string]$Arguments[0])
    $ssh = Get-OpenSshCommand 'ssh.exe'
    Write-Output "Testing '$name'..."
    & $ssh '-o' 'BatchMode=yes' '-o' 'ConnectTimeout=5' $name 'true'
    if ($LASTEXITCODE -ne 0) { Fail-Macssh "authentication failed for '$name'" }
    Write-Output "Authentication succeeded for '$name'."
    return 0
}

function Run-Put {
    param([object[]]$Arguments)
    if ($Arguments.Count -lt 2 -or $Arguments.Count -gt 3) { Fail-Macssh 'usage: macssh put <name> <local> [remote]' }
    $name = Resolve-HostName ([string]$Arguments[0])
    $localPath = [string]$Arguments[1]
    $remotePath = if ($Arguments.Count -eq 3) { [string]$Arguments[2] } else { '' }
    Assert-SingleLine 'path' $localPath
    Assert-SingleLine 'path' $remotePath
    if (-not (Test-Path -LiteralPath $localPath)) { Fail-Macssh "local path not found: $localPath" }
    $scp = Get-OpenSshCommand 'scp.exe'
    $destination = $name + ':' + $remotePath
    Write-Output "Uploading '$localPath' to '$destination'"
    $scpArgs = @()
    if (Test-Path -LiteralPath $localPath -PathType Container) { $scpArgs += '-r' }
    $scpArgs += $localPath
    $scpArgs += $destination
    & $scp @scpArgs
    return $LASTEXITCODE
}

function Run-Get {
    param([object[]]$Arguments)
    if ($Arguments.Count -lt 2 -or $Arguments.Count -gt 3) { Fail-Macssh 'usage: macssh get <name> <remote> [local]' }
    $name = Resolve-HostName ([string]$Arguments[0])
    $remotePath = [string]$Arguments[1]
    $localPath = if ($Arguments.Count -eq 3) { [string]$Arguments[2] } else { '.' }
    Assert-SingleLine 'path' $remotePath
    Assert-SingleLine 'path' $localPath
    $scp = Get-OpenSshCommand 'scp.exe'
    Write-Output "Downloading '$name`:$remotePath' to '$localPath'"
    & $scp '-r' ($name + ':' + $remotePath) $localPath
    return $LASTEXITCODE
}

function Ensure-TunnelDir {
    Ensure-Directory $script:TunnelDir
}

function Get-TunnelStatePath {
    param([string]$Name, [string]$LocalPort)
    return Join-Path $script:TunnelDir ($Name + '-' + $LocalPort + '.json')
}

function Read-TunnelState {
    param([string]$Path)
    try { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json) }
    catch { return $null }
}

function Test-TunnelProcess {
    param($State)
    try {
        $process = Get-Process -Id ([int]$State.ProcessId) -ErrorAction Stop
        if ($process.ProcessName -ne 'ssh') { return $false }
        if ($State.StartTimeUtc) {
            $expected = [DateTime]::Parse([string]$State.StartTimeUtc).ToUniversalTime()
            $actual = $process.StartTime.ToUniversalTime()
            if ([Math]::Abs(($actual - $expected).TotalSeconds) -gt 2) { return $false }
        }
        return $true
    }
    catch { return $false }
}

function Get-ActiveTunnelStates {
    Ensure-TunnelDir
    $states = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $script:TunnelDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $state = Read-TunnelState $file.FullName
        if ($null -eq $state -or -not (Test-TunnelProcess $state)) {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
            continue
        }
        $state | Add-Member -NotePropertyName StatePath -NotePropertyValue $file.FullName -Force
        $states += $state
    }
    return $states
}

function Run-TunnelStart {
    param([object[]]$Arguments)
    if ($Arguments.Count -gt 0 -and $Arguments[0] -eq 'start') {
        if ($Arguments.Count -eq 1) { $Arguments = @() } else { $Arguments = $Arguments[1..($Arguments.Count - 1)] }
    }
    if ($Arguments.Count -lt 2) { Fail-Macssh 'usage: macssh tunnel [start] <name> <remote-port> [--local LOCAL_PORT] [--bind ADDRESS] [--compress]' }
    $name = Resolve-HostName ([string]$Arguments[0])
    $remotePort = [string]$Arguments[1]
    $localPort = ''
    $bindAddress = '127.0.0.1'
    $compress = $false
    $index = 2
    while ($index -lt $Arguments.Count) {
        $option = [string]$Arguments[$index]
        switch ($option) {
            '--compress' { $compress = $true; $index++; continue }
            '-compress' { $compress = $true; $index++; continue }
            '--local' {
                if ($index + 1 -ge $Arguments.Count) { Fail-Macssh '--local requires a port' }
                $localPort = [string]$Arguments[$index + 1]; $index += 2; continue
            }
            '-local' {
                if ($index + 1 -ge $Arguments.Count) { Fail-Macssh '-local requires a port' }
                $localPort = [string]$Arguments[$index + 1]; $index += 2; continue
            }
            '--bind' {
                if ($index + 1 -ge $Arguments.Count) { Fail-Macssh '--bind requires an IPv4 address' }
                $bindAddress = [string]$Arguments[$index + 1]; $index += 2; continue
            }
            '-bind' {
                if ($index + 1 -ge $Arguments.Count) { Fail-Macssh '-bind requires an IPv4 address' }
                $bindAddress = [string]$Arguments[$index + 1]; $index += 2; continue
            }
            default { Fail-Macssh "unknown tunnel option: $option" }
        }
    }
    Assert-Port $remotePort
    if (-not $localPort) { $localPort = $remotePort }
    Assert-Port $localPort
    Assert-IPv4 $bindAddress

    foreach ($state in @(Get-ActiveTunnelStates)) {
        if ([string]$state.LocalPort -eq $localPort) {
            Fail-Macssh "local port $localPort is already used by tunnel '$($state.Name)'"
        }
    }

    $ssh = Get-OpenSshCommand 'ssh.exe'
    Ensure-TunnelDir
    $errorFile = Join-Path $script:TunnelDir ('.start-' + [Guid]::NewGuid().ToString('N') + '.err')
    $sshArgs = @('-N', '-T', '-o', 'ExitOnForwardFailure=yes', '-o', 'BatchMode=yes')
    if ($compress) { $sshArgs += '-C' }
    $sshArgs += '-L'
    $sshArgs += ($bindAddress + ':' + $localPort + ':127.0.0.1:' + $remotePort)
    $sshArgs += $name
    $process = $null
    try {
        $process = Start-Process -FilePath $ssh -ArgumentList $sshArgs -PassThru -WindowStyle Hidden -RedirectStandardError $errorFile
        Start-Sleep -Milliseconds 900
        if ($process.HasExited) {
            $details = ''
            if (Test-Path -LiteralPath $errorFile) { $details = (Get-Content -LiteralPath $errorFile -Raw).Trim() }
            if ($details) { Fail-Macssh "cannot start tunnel: $details" }
            Fail-Macssh 'cannot start tunnel'
        }
        $state = [PSCustomObject]@{
            Name = $name
            LocalPort = [int]$localPort
            RemotePort = [int]$remotePort
            BindAddress = $bindAddress
            ProcessId = $process.Id
            StartTimeUtc = $process.StartTime.ToUniversalTime().ToString('o')
            Compress = $compress
        }
        $statePath = Get-TunnelStatePath $name $localPort
        Write-Utf8NoBom $statePath (($state | ConvertTo-Json -Depth 3) + "`r`n")
    }
    catch {
        if ($null -ne $process -and -not $process.HasExited) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    finally {
        Remove-Item -LiteralPath $errorFile -Force -ErrorAction SilentlyContinue
    }
    Write-Output "Started tunnel '$name': $bindAddress`:$localPort -> 127.0.0.1:$remotePort"
}

function Run-TunnelList {
    param([object[]]$Arguments)
    if ($Arguments.Count -ne 0) { Fail-Macssh 'usage: macssh tunnel list' }
    Write-Output ([string]::Format('{0,-22} {1,-23} {2,-23} {3}', 'HOST', 'LOCAL', 'REMOTE', 'STATUS'))
    $states = @(Get-ActiveTunnelStates)
    foreach ($state in $states) {
        Write-Output ([string]::Format('{0,-22} {1,-23} {2,-23} {3}',
            $state.Name, ($state.BindAddress.ToString() + ':' + $state.LocalPort),
            ('127.0.0.1:' + $state.RemotePort), 'running'))
    }
    if ($states.Count -eq 0) { Write-Output 'No active tunnels.' }
}

function Stop-TunnelState {
    param($State)
    if (Test-TunnelProcess $State) {
        Stop-Process -Id ([int]$State.ProcessId) -Force -ErrorAction Stop
        Write-Output "Stopped tunnel '$($State.Name)' on local port $($State.LocalPort)."
    }
    else {
        Write-Output "Removed stale tunnel '$($State.Name)' on local port $($State.LocalPort)."
    }
    $path = if ($State.StatePath) { [string]$State.StatePath } else { Get-TunnelStatePath $State.Name ([string]$State.LocalPort) }
    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
}

function Run-TunnelStop {
    param([object[]]$Arguments)
    if ($Arguments.Count -eq 1 -and ($Arguments[0] -eq '--all' -or $Arguments[0] -eq '-all')) {
        $states = @(Get-ActiveTunnelStates)
        foreach ($state in $states) { Stop-TunnelState $state }
        if ($states.Count -eq 0) { Write-Output 'No active tunnels.' }
        return
    }
    if ($Arguments.Count -ne 2) { Fail-Macssh 'usage: macssh tunnel stop <name> <local-port>' }
    $name = [string]$Arguments[0]
    $localPort = [string]$Arguments[1]
    Assert-Name $name
    Assert-Port $localPort
    foreach ($state in @(Get-ActiveTunnelStates)) {
        if ($state.Name -ceq $name -and [string]$state.LocalPort -eq $localPort) {
            Stop-TunnelState $state
            return
        }
    }
    Fail-Macssh "no managed tunnel for '$name' on local port $localPort"
}

function Run-Tunnel {
    param([object[]]$Arguments)
    if ($Arguments.Count -eq 0) { Fail-Macssh 'usage: macssh tunnel [start] <name> <remote-port> [--local LOCAL_PORT] [--bind ADDRESS]' }
    $operation = [string]$Arguments[0]
    if ($operation -in @('list', 'ls')) {
        $rest = @(if ($Arguments.Count -gt 1) { $Arguments[1..($Arguments.Count - 1)] })
        Run-TunnelList $rest
        return
    }
    if ($operation -in @('stop', 'rm', 'kill')) {
        $rest = @(if ($Arguments.Count -gt 1) { $Arguments[1..($Arguments.Count - 1)] })
        Run-TunnelStop $rest
        return
    }
    Run-TunnelStart $Arguments
}

function Run-Remove {
    param([object[]]$Arguments)
    if ($Arguments.Count -ne 1) { Fail-Macssh 'remove requires a host name' }
    $name = [string]$Arguments[0]
    Assert-Name $name
    if ($null -eq (Get-HostRecord $name)) { Fail-Macssh "unknown host: $name" }
    $reply = Read-Host "Remove '$name'? [y/N]"
    if ($reply -notmatch '^(y|yes)$') { Fail-Macssh 'cancelled' }
    Remove-HostBlock $name
    Write-Output "Removed '$name'."
}

function Run-Config {
    param([object[]]$Arguments)
    if ($Arguments.Count -ne 0) { Fail-Macssh 'usage: macssh config' }
    Ensure-Config
    $editor = if ($env:VISUAL) { $env:VISUAL } elseif ($env:EDITOR) { $env:EDITOR } else { 'notepad.exe' }
    & $editor $script:ConfigFile
}

function Main {
    param([object[]]$Arguments)
    $command = if ($Arguments.Count -gt 0) { [string]$Arguments[0] } else { 'connect' }
    $rest = @(if ($Arguments.Count -gt 1) { $Arguments[1..($Arguments.Count - 1)] })
    switch ($command) {
        'add' { Run-Add $rest; return 0 }
        'list' { Run-List $rest; return 0 }
        'ls' { Run-List $rest; return 0 }
        'connect' { return (Run-Connect $rest) }
        'ssh' { return (Run-Connect $rest) }
        '--log' { Fail-Macssh '--log is not supported by the native Windows build' }
        'tunnel' { Run-Tunnel $rest; return 0 }
        'port' { Run-Tunnel $rest; return 0 }
        'test' { return (Run-Test $rest) }
        'put' { return (Run-Put $rest) }
        'upload' { return (Run-Put $rest) }
        'get' { return (Run-Get $rest) }
        'download' { return (Run-Get $rest) }
        'edit' {
            if ($rest.Count -ne 1) { Fail-Macssh 'edit requires a host name' }
            Run-Add $rest $true
            return 0
        }
        'remove' { Run-Remove $rest; return 0 }
        'rm' { Run-Remove $rest; return 0 }
        'config' { Run-Config $rest; return 0 }
        'path' {
            if ($rest.Count -ne 0) { Fail-Macssh 'usage: macssh path' }
            Ensure-Config
            Write-Output $script:ConfigFile
            return 0
        }
        'version' { Write-Output "macssh $script:Version"; return 0 }
        '--version' { Write-Output "macssh $script:Version"; return 0 }
        '-v' { Write-Output "macssh $script:Version"; return 0 }
        'help' { Show-Usage; return 0 }
        '--help' { Show-Usage; return 0 }
        '-h' { Show-Usage; return 0 }
        default { Fail-Macssh "unknown command: $command (run 'macssh help')" }
    }
}

$mainResult = @(Main $args)
if ($mainResult.Count -eq 0) {
    exit 0
}

# PowerShell writes both normal command output and return values to the same
# success stream. Main always emits its numeric exit code last, so forward any
# preceding output before converting the final item to the process exit code.
if ($mainResult.Count -gt 1) {
    $mainResult[0..($mainResult.Count - 2)] | Write-Output
}
exit ([int]$mainResult[$mainResult.Count - 1])
