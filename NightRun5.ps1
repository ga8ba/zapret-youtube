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
    # Repository and branch that host NightRun5.dll.
    [string]$Repo = 'ga8ba/zapret-youtube',
    [string]$Branch = 'main',
    # Explicit DLL URL. Overrides -Repo/-Branch.
    [string]$DllUrl = '',
    # Local test path, for example: -DllPath .\build\NightRun5.dll
    [string]$DllPath = '',
    [switch]$KeepConsole,
    # Download and validate the DLL, then exit without launching rundll32.
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dllName = 'NightRun5.dll'
if (-not $DllUrl) {
    # Direct raw host: github.com/.../raw/... redirects here, and that redirect
    # is a common point for "connection unexpectedly closed" errors.
    $DllUrl = "https://raw.githubusercontent.com/zapret-youtube/refs/heads/main/NightRun5.dll"
}

function Get-RemoteDll {
    param(
        [string]$Url,
        [string]$Destination,
        # Empty for a custom URL: the API fallback must use the same repo.
        [string]$ApiRepo = '',
        [string]$ApiBranch = '',
        [string]$ApiPath = ''
    )

    # Prefer the direct raw URL, keep the original as a fallback, and retry
    # because GitHub occasionally closes a large download mid-transfer.
    $sources = @($Url)
    if ($Url -match '^https://github\.com/([^/]+)/([^/]+)/raw/(.+)$') {
        $raw = 'https://raw.githubusercontent.com/' + $Matches[1] + '/' +
            $Matches[2] + '/' + $Matches[3]
        $sources = @($raw) + $sources
    } elseif ($Url -match '^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/refs/heads/(.+)$') {
        $sources += 'https://github.com/' + $Matches[1] + '/' +
            $Matches[2] + '/raw/refs/heads/' + $Matches[3]
    }

    $lastError = 'неизвестная ошибка загрузки'
    foreach ($source in ($sources | Select-Object -Unique)) {
        for ($attempt = 1; $attempt -le 4; ++$attempt) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            try {
                Invoke-WebRequest -UseBasicParsing -Uri $source -OutFile $Destination `
                    -Headers @{ 'User-Agent' = 'NightRun5'; 'Cache-Control' = 'no-cache' } `
                    -TimeoutSec 60 -ErrorAction Stop
                $file = Get-Item -LiteralPath $Destination -ErrorAction Stop
                if ($file.Length -lt 300000) {
                    throw ('файл слишком маленький: ' + $file.Length)
                }
                return $source
            } catch {
                $lastError = $_.Exception.Message
                Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
                if ($attempt -lt 4) {
                    Start-Sleep -Seconds (2 * $attempt)
                }
            }
        }
    }

    # GitHub API returns the file as base64 JSON. This bypasses raw binary
    # downloads that some proxies/AV reset mid-transfer.
    if ($ApiRepo -and $ApiBranch -and $ApiPath) {
        try {
            $headers = @{
                'User-Agent' = 'NightRun5'
                'Accept' = 'application/vnd.github+json'
                'Cache-Control' = 'no-cache'
            }
            $metaUri = 'https://api.github.com/repos/' + $ApiRepo +
                '/contents/' + $ApiPath + '?ref=' + [Uri]::EscapeDataString($ApiBranch)
            $meta = Invoke-RestMethod -Uri $metaUri -Headers $headers `
                -TimeoutSec 60 -ErrorAction Stop
            if (-not $meta.sha) { throw 'GitHub API не вернул sha файла' }

            $blobUri = 'https://api.github.com/repos/' + $ApiRepo +
                '/git/blobs/' + $meta.sha
            $blob = Invoke-RestMethod -Uri $blobUri -Headers $headers `
                -TimeoutSec 60 -ErrorAction Stop
            if ($blob.encoding -ne 'base64' -or -not $blob.content) {
                throw 'GitHub API вернул пустой файл'
            }

            $bytes = [Convert]::FromBase64String(($blob.content -replace '\s', ''))
            if ($bytes.Length -lt 300000) {
                throw ('файл слишком маленький: ' + $bytes.Length)
            }
            [IO.File]::WriteAllBytes($Destination, $bytes)
            return 'GitHub API'
        } catch {
            $lastError = $_.Exception.Message
        }
    }

    throw $lastError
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
    # Older loader copies could leave one NightRun5-<guid>.dll per launch when
    # the one-shot cleanup lost the race with rundll32. A loaded DLL cannot be
    # deleted, so this only removes files that no running overlay still owns.
    $tempRoot = [IO.Path]::GetTempPath()
    foreach ($pattern in @('NightRun5-*.dll', 'NightRun5-mapper.log')) {
        Get-ChildItem -LiteralPath $tempRoot -Filter $pattern -File -ErrorAction SilentlyContinue |
            ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            }
    }
}

# Do not force-kill an existing overlay: if silent aim is patched, killing
# rundll32 leaves modified bytes in the game. F10 restores them first.
$existing = @(
    Get-CimInstance Win32_Process -Filter "Name='rundll32.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match '(?i)NightRun5' }
)
if (-not $VerifyOnly -and $existing.Count -gt 0) {
    Write-Host 'NightRun5 уже запущен. Нажми F10 в игре и запусти команду снова.' -ForegroundColor Yellow
    if ($KeepConsole) { Read-Host 'Enter для выхода' }
    exit 1
}

Remove-StaleLoaderFiles

$tempDll = Join-Path $env:TEMP ('NightRun5-' + [Guid]::NewGuid().ToString('N') + '.dll')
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
        foreach ($candidate in @(
            (Join-Path $scriptRoot $dllName),
            (Join-Path $scriptRoot ('build\' + $dllName)),
            (Join-Path $scriptRoot ('publish\' + $dllName))
        )) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $localDll = $candidate
                break
            }
        }
    }
}
$explicitUrl = $PSBoundParameters.ContainsKey('DllUrl')

if ($DllPath) {
    if (-not (Test-Path -LiteralPath $DllPath -PathType Leaf)) {
        Write-Host ('Не найден DLL: ' + $DllPath) -ForegroundColor Red
        if ($KeepConsole) { Read-Host 'Enter для выхода' }
        exit 1
    }
    Copy-Item -LiteralPath $DllPath -Destination $tempDll -Force
} elseif ($localDll -and -not $explicitUrl) {
    # Local build: useful before publishing to GitHub and while testing a
    # freshly compiled NightRun5.dll.
    Copy-Item -LiteralPath $localDll -Destination $tempDll -Force
} else {
    try {
        # The API fallback is only safe when the URL comes from -Repo/-Branch.
        # A custom -DllUrl may point to another repository entirely.
        $apiRepo = if ($explicitUrl) { '' } else { $Repo }
        $source = Get-RemoteDll -Url $DllUrl -Destination $tempDll `
            -ApiRepo $apiRepo -ApiBranch $Branch -ApiPath $dllName
        if ($source -ne $DllUrl) {
            Write-Host ('DLL скачана через резервный адрес: ' + $source) -ForegroundColor DarkGray
        }
    } catch {
        Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
        Write-Host ('Не удалось скачать ' + $dllName + ': ' + $_.Exception.Message) -ForegroundColor Red
        Write-Host "URL: $DllUrl" -ForegroundColor DarkGray
        if ($DllUrl -match 'CHANGE_ME') {
            Write-Host 'Укажи реальную ссылку в $DllUrl (начало NightRun5.ps1).' -ForegroundColor Yellow
        }
        if ($KeepConsole) { Read-Host 'Enter для выхода' }
        exit 1
    }
}

$downloaded = Get-Item -LiteralPath $tempDll -ErrorAction SilentlyContinue
if (-not $downloaded -or $downloaded.Length -lt 300000) {
    Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
    Write-Host ('Скачанный файл не похож на ' + $dllName + '. Проверь DllUrl.') -ForegroundColor Red
    if ($KeepConsole) { Read-Host 'Enter для выхода' }
    exit 1
}

if ($VerifyOnly) {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $tempDll).Hash
    $source = if ($DllPath) {
        'DllPath: ' + $DllPath
    } elseif ($localDll -and -not $explicitUrl) {
        'local: ' + $localDll
    } else {
        'URL: ' + $DllUrl
    }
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
    $message = 'Не удалось запустить rundll32: ' + $_.Exception.Message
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
$env:NIGHTRUN5_CLEANUP_PID = [string]$process.Id
$cleanup = @'
$ErrorActionPreference = 'SilentlyContinue'
$path = $env:NIGHTRUN5_CLEANUP_DLL
$waitPid = 0
[void][int]::TryParse($env:NIGHTRUN5_CLEANUP_PID, [ref]$waitPid)
if (-not $path) { exit 0 }

# Wait until rundll32 has mapped the DLL. An exclusive open fails while the
# image is loaded, so this avoids deleting the file before a slow injection.
$mapped = $false
for ($i = 0; $i -lt 300; $i++) {
    if (-not (Test-Path -LiteralPath $path)) { exit 0 }
    try {
        $stream = [IO.File]::Open($path, [IO.FileMode]::Open,
            [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $stream.Close()
    } catch {
        $mapped = $true
        break
    }
    if ($waitPid -gt 0 -and -not (Get-Process -Id $waitPid -ErrorAction SilentlyContinue)) {
        break
    }
    Start-Sleep -Milliseconds 200
}
if (-not $mapped) {
    # UAC can return a different process object. Give the real rundll32 one
    # short grace period; if it never maps the DLL, this was a failed launch.
    Start-Sleep -Seconds 5
}
if ($waitPid -gt 0) {
    Wait-Process -Id $waitPid -ErrorAction SilentlyContinue
}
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
        '-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', $encoded
    ) -WindowStyle Hidden | Out-Null
} catch {
}
Remove-Item Env:\NIGHTRUN5_CLEANUP_DLL, Env:\NIGHTRUN5_CLEANUP_PID -ErrorAction SilentlyContinue

if (-not $KeepConsole) {
    Close-LaunchConsole
}
