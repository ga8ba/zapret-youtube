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
    $localDll = Join-Path $PSScriptRoot 'build\NightRun5.dll'
}

if ($DllPath) {
    if (-not (Test-Path -LiteralPath $DllPath -PathType Leaf)) {
        Write-Host ('Не найден DLL: ' + $DllPath) -ForegroundColor Red
        if ($KeepConsole) { Read-Host 'Enter для выхода' }
        exit 1
    }
    Copy-Item -LiteralPath $DllPath -Destination $tempDll -Force
} elseif (($DllUrl -match 'CHANGE_ME') -and $localDll -and (Test-Path -LiteralPath $localDll -PathType Leaf)) {
    # Local fallback: NightRun5.ps1 is in the project root and build\NightRun5.dll
    # exists. Useful before publishing to GitHub.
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

# The DLL is already mapped into rundll32; the file on disk is no longer needed.
Start-Sleep -Milliseconds 5000
Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
