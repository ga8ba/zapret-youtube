# NightRun5 one-command loader.
#
# Publish in the repository root (branch main):
#   NightRun5.ps1
#   NightRun5.dll
#
# Then run:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "iwr -UseBasicParsing 'https://raw.githubusercontent.com/ga8ba/zapret-youtube/refs/heads/main/NightRun5.ps1' -OutFile "$env:TEMP\NightRun5.ps1"; & "$env:TEMP\NightRun5.ps1"; Remove-Item "$env:TEMP\NightRun5.ps1" -Force"
#
# If your repository is different, change $DllUrl below and the URL in the
# command above. The driver and mapper are embedded in NightRun5.dll.

[CmdletBinding()]
param(
    [string]$DllUrl = 'https://github.com/ga8ba/zapret-youtube/raw/refs/heads/main/NightRun5.dll',
    # Local test path, for example: -DllPath .\build\NightRun5.dll
    [string]$DllPath = '',
    [switch]$KeepConsole
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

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

# Do not force-kill an existing overlay: if silent aim is patched, killing
# rundll32 leaves modified bytes in the game. F10 restores them first.
$existing = @(
    Get-CimInstance Win32_Process -Filter "Name='rundll32.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match '(?i)NightRun5' }
)
if ($existing.Count -gt 0) {
    Write-Host 'NightRun5 уже запущен. Нажми F10 в игре и запусти команду снова.' -ForegroundColor Yellow
    if ($KeepConsole) { Read-Host 'Enter для выхода' }
    exit 1
}

$tempDll = Join-Path $env:TEMP ('NightRun5-' + [Guid]::NewGuid().ToString('N') + '.dll')
$localDll = ''
if ($PSScriptRoot) {
    # A DLL next to the script (publish\NightRun5.dll) or in build\ wins for
    # local testing, so a freshly compiled build is not masked by GitHub.
    foreach ($candidate in @(
        (Join-Path $PSScriptRoot 'NightRun5.dll'),
        (Join-Path $PSScriptRoot 'build\NightRun5.dll')
    )) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $localDll = $candidate
            break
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
        $client = [System.Net.WebClient]::new()
        $client.Headers['User-Agent'] = 'NightRun5'
        $client.DownloadFile($DllUrl, $tempDll)
    } catch {
        Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
        Write-Host ('Не удалось скачать NightRun5.dll: ' + $_.Exception.Message) -ForegroundColor Red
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
    Write-Host 'Скачанный файл не похож на NightRun5.dll. Проверь DllUrl.' -ForegroundColor Red
    if ($KeepConsole) { Read-Host 'Enter для выхода' }
    exit 1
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

# The DLL stays locked by Windows while rundll32 has it loaded, so deleting
# it here would leave one 1 MB temp copy per launch. Wait for the overlay to
# exit (F10) in a hidden process and remove the file only then.
$cleanup = "Wait-Process -Id $($process.Id) -ErrorAction SilentlyContinue; " +
    "Remove-Item -LiteralPath '$tempDll' -Force -ErrorAction SilentlyContinue"
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cleanup))
try {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', $encoded
    ) -WindowStyle Hidden | Out-Null
} catch {
}

if (-not $KeepConsole) {
    Close-LaunchConsole
}
