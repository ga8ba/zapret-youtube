# NightRun5 one-command loader.
#
# Publish in the repository root (branch main):
#   NightRun5.ps1
#   NightRun5.dll
#
# Then run:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $u='https://raw.githubusercontent.com/ga8ba/zapret-youtube/refs/heads/main/NightRun5.ps1'; $p=Join-Path $env:TEMP ('NightRun5-' + [guid]::NewGuid().ToString('N') + '.ps1'); try { iwr -UseBasicParsing $u -OutFile $p; & $p } finally { Remove-Item $p -Force -ErrorAction SilentlyContinue }"
#
# The driver and mapper are embedded in the DLL.

[CmdletBinding()]
param(
    # Explicit DLL URL. Overrides the repository below.
    [string]$DllUrl = '',
    # Local test path, for example: -DllPath .\build\NightRun5.dll
    [string]$DllPath = '',
    # DLL name in the repository (NightRun5.dll).
    [string]$DllName = 'NightRun5.dll',
    [switch]$KeepConsole,
    # Download and validate the DLL, then exit without launching rundll32.
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Repository that hosts NightRun5.dll. Keep owner and repository separate:
# a malformed value makes raw.githubusercontent.com answer 403.
$Owner = 'ga8ba'
$Repository = 'zapret-youtube'
$Branch = 'main'
if (-not $DllName) { $DllName = 'NightRun5.dll' }
# Prefix of the temporary DLL copy in %TEMP%.
$TempDllPrefix = 'nvperfdiagctrl-'

function Assert-NightRun5Dll {
    param([string]$Path)

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.Length -lt 300000) {
        throw ('file is too small: ' + $file.Length + ' bytes')
    }

    $stream = [IO.File]::OpenRead($Path)
    try {
        $magic = New-Object byte[] 2
        if ($stream.Read($magic, 0, 2) -ne 2 -or
            $magic[0] -ne 0x4D -or $magic[1] -ne 0x5A) {
            throw 'file is not a DLL (missing MZ header)'
        }
    } finally {
        $stream.Dispose()
    }
}

function Get-GitHubApiDll {
    param([string]$Destination)

    # JSON/base64 from the GitHub API is not affected by proxies that reset
    # large binary downloads, so it is used as a fallback.
    $headers = @{
        'User-Agent' = 'NightRun5'
        'Accept' = 'application/vnd.github+json'
        'Cache-Control' = 'no-cache'
    }
    $metaUri = 'https://api.github.com/repos/' + $Owner + '/' + $Repository +
        '/contents/' + $DllName + '?ref=' + [Uri]::EscapeDataString($Branch)
    $meta = Invoke-RestMethod -Uri $metaUri -Headers $headers `
        -TimeoutSec 90 -ErrorAction Stop
    if (-not $meta.sha) {
        throw 'GitHub API did not return file sha'
    }

    $blobUri = 'https://api.github.com/repos/' + $Owner + '/' + $Repository +
        '/git/blobs/' + $meta.sha
    $blob = Invoke-RestMethod -Uri $blobUri -Headers $headers `
        -TimeoutSec 90 -ErrorAction Stop
    if ($blob.encoding -ne 'base64' -or -not $blob.content) {
        throw 'GitHub API returned an empty file'
    }

    $bytes = [Convert]::FromBase64String(($blob.content -replace '\s', ''))
    if ($bytes.Length -lt 300000) {
        throw ('file is too small: ' + $bytes.Length + ' bytes')
    }
    [IO.File]::WriteAllBytes($Destination, $bytes)
    Assert-NightRun5Dll -Path $Destination
}

function Get-RemoteDll {
    param([string]$Destination)

    $errors = New-Object 'System.Collections.Generic.List[string]'
    $sources = New-Object 'System.Collections.Generic.List[string]'

    if ($DllUrl) {
        $sources.Add($DllUrl)
        if ($DllUrl -match '^https://github\.com/([^/]+)/([^/]+)/raw/(.+)$') {
            $raw = 'https://raw.githubusercontent.com/' + $Matches[1] + '/' +
                $Matches[2] + '/' + $Matches[3]
            if (-not $sources.Contains($raw)) {
                $sources.Insert(0, $raw)
            }
        } elseif ($DllUrl -match '^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/refs/heads/(.+)$') {
            $sources.Add('https://github.com/' + $Matches[1] + '/' +
                $Matches[2] + '/raw/refs/heads/' + $Matches[3])
        }
    } else {
        $raw = 'https://raw.githubusercontent.com/' + $Owner + '/' +
            $Repository + '/refs/heads/' + $Branch + '/' + $DllName
        $github = 'https://github.com/' + $Owner + '/' + $Repository +
            '/raw/refs/heads/' + $Branch + '/' + $DllName
        $jsdelivr = 'https://cdn.jsdelivr.net/gh/' + $Owner + '/' +
            $Repository + '@' + $Branch + '/' + $DllName

        $sources.Add($raw)
        $sources.Add($github)
        $sources.Add($jsdelivr)
    }

    foreach ($source in $sources) {
        for ($attempt = 1; $attempt -le 3; ++$attempt) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            try {
                Invoke-WebRequest -UseBasicParsing -Uri $source -OutFile $Destination `
                    -Headers @{ 'User-Agent' = 'NightRun5'; 'Cache-Control' = 'no-cache' } `
                    -TimeoutSec 90 -ErrorAction Stop
                Assert-NightRun5Dll -Path $Destination
                return $source
            } catch {
                $errors.Add($source + ' [' + $attempt + '/3]: ' + $_.Exception.Message)
                Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
                if ($attempt -lt 3) {
                    Start-Sleep -Seconds (2 * $attempt)
                }
            }
        }
    }

    if (-not $DllUrl) {
        try {
            Write-Host 'Trying GitHub API fallback...' -ForegroundColor DarkGray
            Get-GitHubApiDll -Destination $Destination
            return 'GitHub API'
        } catch {
            $errors.Add('GitHub API: ' + $_.Exception.Message)
        }
    }

    throw (($errors | Select-Object -Last 5) -join [Environment]::NewLine)
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Detach-Console {
    # Do not hide the whole terminal window (it may be shared with the user's
    # shell). Detaching only this PowerShell process gives the same "no console"
    # result without hiding other tabs/windows.
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NightRunConsole {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool FreeConsole();
}
'@ -ErrorAction SilentlyContinue
        [NightRunConsole]::FreeConsole() | Out-Null
    } catch {
    }
}

function Close-LaunchConsole {
    # When the loader was started from cmd.exe (including a downloaded .cmd
    # wrapper), close that window instead of leaving an empty prompt behind.
    # PowerShell has already detached, so killing the parent cmd cannot stop
    # the injection. Other console tabs are not affected.
    try {
        $self = Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction SilentlyContinue
        if (-not $self) { return }
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($self.ParentProcessId)" -ErrorAction SilentlyContinue
        if (-not $parent -or $parent.Name -ne 'cmd.exe') { return }
        Start-Process -FilePath "$env:SystemRoot\System32\taskkill.exe" `
            -ArgumentList @('/PID', "$($parent.ProcessId)", '/F') `
            -WindowStyle Hidden | Out-Null
    } catch {
    }
}

function Remove-StaleLoaderFiles {
    # Older loader copies could leave one temp DLL per launch when the one-shot
    # cleanup lost the race with rundll32. A loaded DLL cannot be deleted, so
    # this only removes files that no running overlay still owns.
    $tempRoot = [IO.Path]::GetTempPath()
    foreach ($pattern in @('NightRun5-*.dll', ($TempDllPrefix + '*.dll'), 'NightRun5-mapper.log')) {
        Get-ChildItem -LiteralPath $tempRoot -Filter $pattern -File -ErrorAction SilentlyContinue |
            ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            }
    }
}

function Test-OverlayRunning {
    # A loaded overlay image can be found in rundll32's module list. If the
    # process is elevated, module enumeration can fail; in that case a locked
    # temp DLL in %TEMP% is the fallback signal.
    foreach ($process in @(Get-Process -Name 'rundll32' -ErrorAction SilentlyContinue)) {
        try {
            foreach ($module in $process.Modules) {
                if ($module.ModuleName -like 'NightRun5*.dll' -or
                    $module.ModuleName -like ($TempDllPrefix + '*.dll')) {
                    return $true
                }
            }
        } catch {
        }
    }

    $tempRoot = [IO.Path]::GetTempPath()
    foreach ($pattern in @('NightRun5-*.dll', ($TempDllPrefix + '*.dll'))) {
        foreach ($file in @(Get-ChildItem -LiteralPath $tempRoot -Filter $pattern -File -ErrorAction SilentlyContinue)) {
            try {
                $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open,
                    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $stream.Dispose()
            } catch {
                return $true
            }
        }
    }
    return $false
}

# Do not force-kill an existing overlay: if silent aim is patched, killing
# rundll32 leaves modified bytes in the game. F10 restores them first.
if (-not $VerifyOnly -and (Test-OverlayRunning)) {
    Write-Host 'NightRun5 is already running. Press F10 in game and run the command again.' -ForegroundColor Yellow
    if ($KeepConsole) { Read-Host 'Press Enter to exit' }
    exit 1
}

Remove-StaleLoaderFiles

$tempDll = Join-Path $env:TEMP ($TempDllPrefix + [Guid]::NewGuid().ToString('N') + '.dll')
$localDll = ''
if ($PSScriptRoot) {
    # Prefer a local DLL only when the loader is not running from %TEMP%.
    # The one-command loader saves the script there, and an old NightRun5.dll
    # in %TEMP% must never mask the fresh download.
    $scriptRoot = [IO.Path]::GetFullPath($PSScriptRoot)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $scriptRootCmp = $scriptRoot.TrimEnd('\')
    $tempRootCmp = $tempRoot.TrimEnd('\')
    $inTemp = (
        $scriptRootCmp.Equals($tempRootCmp, [StringComparison]::OrdinalIgnoreCase) -or
        $scriptRootCmp.StartsWith($tempRootCmp + '\', [StringComparison]::OrdinalIgnoreCase)
    )
    if (-not $inTemp) {
        # build/ and publish/ win over a possibly stale copy in the root.
        foreach ($candidate in @(
            (Join-Path $scriptRoot ('build\' + $DllName)),
            (Join-Path $scriptRoot ('publish\' + $DllName)),
            (Join-Path $scriptRoot $DllName)
        )) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $localDll = $candidate
                break
            }
        }
    }
}

$source = ''
if ($DllPath) {
    if (-not (Test-Path -LiteralPath $DllPath -PathType Leaf)) {
        Write-Host ('DLL not found: ' + $DllPath) -ForegroundColor Red
        if ($KeepConsole) { Read-Host 'Press Enter to exit' }
        exit 1
    }
    Copy-Item -LiteralPath $DllPath -Destination $tempDll -Force
    $source = 'DllPath: ' + $DllPath
} elseif ($localDll -and -not $DllUrl) {
    # Local build: useful before publishing to GitHub and while testing a
    # freshly compiled NightRun5.dll.
    Copy-Item -LiteralPath $localDll -Destination $tempDll -Force
    $source = 'local: ' + $localDll
} else {
    try {
        Write-Host ('Downloading ' + $DllName + '...') -ForegroundColor DarkGray
        $source = 'URL: ' + (Get-RemoteDll -Destination $tempDll)
    } catch {
        Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
        Write-Host ('Failed to download ' + $DllName + ':') -ForegroundColor Red
        Write-Host $_.Exception.Message -ForegroundColor Red
        Write-Host 'Check VPN/proxy/antivirus and try again.' -ForegroundColor Yellow
        if ($KeepConsole) { Read-Host 'Press Enter to exit' }
        exit 1
    }
}

$downloaded = Get-Item -LiteralPath $tempDll -ErrorAction SilentlyContinue
if (-not $downloaded) {
    Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
    Write-Host ('File ' + $DllName + ' was not found after download.') -ForegroundColor Red
    if ($KeepConsole) { Read-Host 'Press Enter to exit' }
    exit 1
}

try {
    Assert-NightRun5Dll -Path $tempDll
} catch {
    Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
    Write-Host ('Downloaded file is not ' + $DllName + ': ' + $_.Exception.Message) -ForegroundColor Red
    if ($KeepConsole) { Read-Host 'Press Enter to exit' }
    exit 1
}

if ($VerifyOnly) {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $tempDll).Hash
    Write-Host ('OK: ' + $source)
    Write-Host ('DLL: ' + $tempDll)
    Write-Host ('Size: ' + $downloaded.Length)
    Write-Host ('SHA256: ' + $hash)
    Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
    exit 0
}

if (-not $KeepConsole) {
    Detach-Console
}

$admin = Test-Admin
$argument = '"' + $tempDll + '",Run'

try {
    if ($admin) {
        $process = Start-Process -FilePath 'rundll32.exe' -ArgumentList $argument -PassThru -WindowStyle Hidden
    } else {
        # The driver needs administrator rights: show the UAC prompt.
        $process = Start-Process -FilePath 'rundll32.exe' -ArgumentList $argument -Verb RunAs -PassThru
    }
} catch {
    Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
    $message = 'Failed to start rundll32: ' + $_.Exception.Message
    if ($KeepConsole) {
        Write-Host $message -ForegroundColor Red
    } else {
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show($message, 'NightRun5') | Out-Null
        } catch {
        }
    }
    exit 1
}

# The DLL stays locked by Windows while rundll32 has it loaded, so it cannot
# be deleted immediately. Keep a hidden helper until the overlay exits, then
# retry: a single shot can lose the race with UAC or a slow unmount and leave
# a 1 MB temp copy behind.
$env:NIGHTRUN5_CLEANUP_DLL = $tempDll
$cleanup = @'
$ErrorActionPreference = 'SilentlyContinue'
$path = $env:NIGHTRUN5_CLEANUP_DLL
if (-not $path) { exit 0 }

# Wait up to 2 minutes for rundll32 to map the image. While the image is
# mapped, an exclusive open fails; that is the signal the launch succeeded.
$mapped = $false
for ($i = 0; $i -lt 600; $i++) {
    if (-not (Test-Path -LiteralPath $path)) { exit 0 }
    try {
        $stream = [IO.File]::Open($path, [IO.FileMode]::Open,
            [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $stream.Dispose()
    } catch {
        $mapped = $true
        break
    }
    Start-Sleep -Milliseconds 200
}
if (-not $mapped) {
    # The launch failed or UAC was cancelled; nothing is using the file.
    Start-Sleep -Seconds 3
}

# Retry for up to 24 hours: Windows unlocks the file only after the overlay
# exits, and F10 may be pressed much later.
for ($i = 0; $i -lt 43200; $i++) {
    if (-not (Test-Path -LiteralPath $path)) { exit 0 }
    try {
        Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        exit 0
    } catch {
        Start-Sleep -Seconds 2
    }
}
'@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cleanup))
try {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-EncodedCommand', $encoded
    ) -WindowStyle Hidden | Out-Null
} catch {
}
Remove-Item Env:\NIGHTRUN5_CLEANUP_DLL -ErrorAction SilentlyContinue

if (-not $KeepConsole) {
    Close-LaunchConsole
}
