# Can a phone reach this PC? A container is another machine on another network ("public", as
# Windows calls every new one), so the connection goes through the real firewall.
#   1. with the rule of the installer,
#   2. with a block rule, as version 0.1.39 and the question of Windows made it,
#   3. after "AYIMEServer.exe /firewall", which the settings app offers in that case.
param([Parameter(Mandatory)][string]$Server)
$ErrorActionPreference = 'Stop'

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { Write-Host 'no docker: skipped'; exit 0 }
$image = 'mcr.microsoft.com/windows/nanoserver:ltsc2025'
docker pull -q $image
if ($LASTEXITCODE) { Write-Host '::warning::no container image: reachability not tested'; exit 0 }
$ip = (Get-NetIPAddress -InterfaceAlias 'vEthernet (nat)' -AddressFamily IPv4 | Select-Object -First 1).IPAddress
Get-NetConnectionProfile | Format-Table Name, InterfaceAlias, NetworkCategory | Out-String | Write-Host

$pipeName = "AYIME.$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value).control"
function Status {
  $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $pipeName, [IO.Pipes.PipeDirection]::InOut)
  try {
    $pipe.Connect(5000)
    $pipe.ReadMode = [IO.Pipes.PipeTransmissionMode]::Message
    $request = [Text.Encoding]::UTF8.GetBytes('{"cmd":"sync.status"}')
    $pipe.Write($request, 0, $request.Length)
    $answer = [byte[]]::new(65536)
    $size = $pipe.Read($answer, 0, $answer.Length)
    [Text.Encoding]::UTF8.GetString($answer, 0, $size) | ConvertFrom-Json
  } finally { $pipe.Dispose() }
}
function Firewall {   # what the settings page would show
  $null = Status
  Start-Sleep 4       # it looks again after three seconds
  $null = Status
  Start-Sleep 3
  (Status).firewall
}
function Reached {
  docker run --rm $image curl.exe -s -o NUL -m 6 "http://${ip}:$port/"
  $code = $LASTEXITCODE
  Write-Host "  curl from the container: $code"
  $code -notin 6, 7, 28   # refused or no answer; anything else means that we are connected
}

$file = Join-Path $env:APPDATA 'AY-IME\settings.json'
$before = if (Test-Path $file) { Get-Content $file -Raw } else { '{}' }
[IO.File]::WriteAllText($file, '{"sync":{"enabled":true}}')
$failed = 0
function Check($what, $state, $reached) {
  $now = Firewall
  $can = Reached
  Write-Host "${what}: firewall $now, reached $can"
  if ($now -ne $state -or $can -ne $reached) {
    Write-Host "::error::${what}: expected $state / $reached"
    $script:failed = 1
  }
}
try {
  for ($i = 0; $i -lt 20 -and -not (Status).listening; $i++) { Start-Sleep 1 }
  $status = Status
  $port = $status.port
  Write-Host "listening: $($status.listening), port $port, addresses: $($status.addresses -join ', '); asking for $ip"
  if ($status.addresses -notcontains $ip) { Write-Host '::error::an address of this PC is missing'; $failed = 1 }
  netsh advfirewall firewall show rule name="AY-IME LAN sync" verbose | Out-String | Write-Host
  Check 'installed' 'open' $true
  netsh advfirewall firewall add rule name="AY-IME LAN sync" dir=in action=block program="$Server" protocol=TCP profile=public enable=yes | Out-Null
  Check 'blocked on public networks' 'blocked' $false
  $fix = Start-Process $Server -ArgumentList '/firewall' -PassThru -Wait
  Write-Host "/firewall: exit code $($fix.ExitCode)"
  Check 'after the fix' 'open' $true
} finally {
  [IO.File]::WriteAllText($file, $before)
}
exit $failed
