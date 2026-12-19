param(
  [ValidateSet("Run","Compare","List","Check")][string]$Action = "Run",
  [string]$Label = "snapshot",
  [string]$Router = "192.168.10.1",
  [string]$Before,
  [string]$After,
  [int]$ServerId = 0,
  [switch]$SkipSpeedtest
)

$ErrorActionPreference = "Continue"
$BaseDir = $PSScriptRoot
$RunsDir = Join-Path $BaseDir "runs"
$BinDir  = Join-Path $BaseDir "bin"
New-Item -ItemType Directory -Force -Path $RunsDir, $BinDir | Out-Null

function Find-Tool([string]$Name) {
  $local = Join-Path $BinDir "$Name.exe"
  if (Test-Path $local) { return $local }
  $cmd = Get-Command $Name -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

function Get-LanContext([string]$Target) {
  $lan = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceAlias -notmatch 'Tailscale' -and $_.IPAddress -like '192.168.10.*' } | Select-Object -First 1
  if ($lan) {
    $ip = $lan.IPAddress
    $ifAlias = $lan.InterfaceAlias
  } else {
    $r = Find-NetRoute -RemoteIPAddress $Target -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress } | Select-Object -First 1
    $ip = if ($r) { $r.IPAddress } else { "192.168.10.148" }
    $ifAlias = if ($r) { (Get-NetIPAddress -IPAddress $ip -ErrorAction SilentlyContinue | Select-Object -First 1).InterfaceAlias } else { "Unknown" }
  }
  $adapter = Get-NetAdapter -Name $ifAlias -ErrorAction SilentlyContinue
  $profile = (Get-NetConnectionProfile -InterfaceAlias $ifAlias -ErrorAction SilentlyContinue).NetworkCategory
  return [PSCustomObject]@{
    IP        = $ip
    Interface = $ifAlias
    LinkSpeed = if ($adapter) { $adapter.LinkSpeed } else { "Unknown" }
    MediaType = if ($adapter) { $adapter.PhysicalMediaType } else { "Unknown" }
    Profile   = if ($profile) { "$profile" } else { "Unknown" }
  }
}

function Resolve-RunFile([string]$Spec) {
  if (Test-Path $Spec) { return (Resolve-Path $Spec).Path }
  $match = Get-ChildItem -Path $RunsDir -Filter "*$Spec*.json" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($match) { return $match.FullName }
  return $null
}

function Invoke-Check {
  $ctx = Get-LanContext $Router
  $st = Find-Tool "speedtest"
  $ip = Find-Tool "iperf3"
  $sshRes = & ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$Router" "echo OK" 2>$null
  $sshOk = ($LASTEXITCODE -eq 0 -and ($sshRes -join "").Trim() -eq "OK")
  $fwUdp = Get-NetFirewallRule -DisplayName "FW-Bench iPerf3 UDP" -ErrorAction SilentlyContinue

  Write-Host "`n=== FW-Bench Environment Check ($BaseDir) ===" -ForegroundColor Cyan
  Write-Host ("  speedtest.exe     : " + $(if ($st) { $st } else { "MISSING" })) -ForegroundColor $(if ($st) { "Green" } else { "Yellow" })
  Write-Host ("  iperf3.exe        : " + $(if ($ip) { $ip } else { "MISSING" })) -ForegroundColor $(if ($ip) { "Green" } else { "Yellow" })
  Write-Host ("  Passwordless SSH  : " + $(if ($sshOk) { "OK (root@$Router)" } else { "NOT CONFIGURED" })) -ForegroundColor $(if ($sshOk) { "Green" } else { "Red" })
  Write-Host ("  Firewall UDP 5201 : " + $(if ($fwUdp) { "Allowed" } else { "MISSING" })) -ForegroundColor $(if ($fwUdp) { "Green" } else { "Yellow" })
  Write-Host ("  Active NIC        : $($ctx.Interface) ($($ctx.IP), $($ctx.LinkSpeed), Profile=$($ctx.Profile))") -ForegroundColor $(if ($ctx.Profile -eq "Private") { "Green" } else { "Yellow" })
  Write-Host ("  Saved Runs        : " + (Get-ChildItem $RunsDir -Filter "*.json").Count) -ForegroundColor Cyan
}

function Invoke-Bench {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  $ctx = Get-LanContext $Router
  $m = [ordered]@{ LABEL = $Label; TIMESTAMP = $ts; PC_NIC = "$($ctx.Interface) ($($ctx.LinkSpeed))" }

  if ($ctx.Profile -ne "Private") {
    Write-Host "[!] Warning: Active network profile is '$($ctx.Profile)' (firewall rule expects 'Private')." -ForegroundColor Yellow
  }
  if ($ctx.MediaType -match "802\.11|Wireless") {
    Write-Host "[!] Warning: Routing to $Router over Wi-Fi ($($ctx.Interface)) instead of wired Ethernet." -ForegroundColor Yellow
  }

  $stExe = Find-Tool "speedtest"
  if ($SkipSpeedtest) {
    Write-Host "[1/4] Skipping Speedtest (-SkipSpeedtest)." -ForegroundColor DarkGray
  } elseif ($stExe) {
    $stArgs = @("--accept-license","--accept-gdpr","--format=json")
    if ($ServerId -gt 0) { $stArgs += @("-s", "$ServerId") }
    Write-Host "[1/4] Running wired Speedtest + loaded latency on laptop..." -ForegroundColor Cyan
    $stRaw = & $stExe @stArgs 2>$null
    $jsonLine = ($stRaw | Where-Object { $_ -match '^\{.*\}$' } | Select-Object -Last 1)
    if ($jsonLine) {
      $st = $jsonLine | ConvertFrom-Json
      $m["PC_DL_MBPS"]      = [math]::Round(($st.download.bandwidth * 8) / 1000000, 1)
      $m["PC_UL_MBPS"]      = [math]::Round(($st.upload.bandwidth * 8) / 1000000, 1)
      $m["PC_IDLE_PING_MS"] = [math]::Round($st.ping.latency, 2)
      $m["PC_JITTER_MS"]    = [math]::Round($st.ping.jitter, 2)
      $m["PC_DL_BLOAT_MS"]  = [math]::Round($st.download.latency.iqm - $st.ping.latency, 2)
      $m["PC_UL_BLOAT_MS"]  = [math]::Round($st.upload.latency.iqm - $st.ping.latency, 2)
      $m["PC_LOSS_PCT"]     = if ($null -ne $st.packetLoss) { [math]::Round($st.packetLoss, 2) } else { 0 }
      $m["PC_SERVER"]       = $st.server.name
      $m["PC_SERVER_ID"]    = $st.server.id
    }
  } else {
    Write-Host "[1/4] speedtest.exe not found in $BinDir (skipping)." -ForegroundColor Yellow
  }

  Write-Host "[2/4] Starting temporary iPerf3 server ($($ctx.IP)) & running OpenWrt + Oracle VM suite..." -ForegroundColor Cyan
  $ipExe = Find-Tool "iperf3"
  $ipProc = $null
  if ($ipExe) {
    $ipProc = Start-Process -FilePath $ipExe -ArgumentList "-s" -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 1
  }

  $routerLogPath = $null
  try {
    $cmd = "(grep -v '^LAN_IPERF_HOST=' /etc/fw-bench/suite.conf 2>/dev/null; echo 'LAN_IPERF_HOST=$($ctx.IP)') > /etc/fw-bench/suite.conf.tmp && " +
           "mv /etc/fw-bench/suite.conf.tmp /etc/fw-bench/suite.conf && /etc/fw-bench/fw-suite.sh $Label"
    $sshOut = & ssh "root@$Router" $cmd 2>&1
  } finally {
    if ($ipProc -and !$ipProc.HasExited) { Stop-Process -Id $ipProc.Id -Force -ErrorAction SilentlyContinue }
  }

  foreach ($line in $sshOut) {
    if ($line -match '^ROUTER_LOG=(.+)$') { $routerLogPath = $Matches[1].Trim(); continue }
    if ($line -match '^([A-Z0-9_]+)=(.*)$') {
      $k = $Matches[1]; $v = $Matches[2].Trim()
      $num = 0.0
      if ([double]::TryParse($v, [ref]$num)) { $m[$k] = $num } else { $m[$k] = $v }
    }
  }

  $revSafe = if ($m["REVISION"]) { ($m["REVISION"] -replace '[^A-Za-z0-9._+-]','') } else { "unknown" }
  $baseName = "${ts}_${Label}_${revSafe}"
  $jsonFile = Join-Path $RunsDir "$baseName.json"
  $rawFile  = Join-Path $RunsDir "$baseName.log"

  Write-Host "[3/4] Archiving raw router diagnostic log locally..." -ForegroundColor Cyan
  if ($routerLogPath) {
    & ssh "root@$Router" "cat '$routerLogPath'" 2>$null | Set-Content -Path $rawFile -Encoding UTF8
  }

  Write-Host "[4/4] Saving unified numeric baseline: $jsonFile" -ForegroundColor Green
  $m | ConvertTo-Json -Depth 4 | Set-Content -Path $jsonFile -Encoding UTF8
  $m.GetEnumerator() | ForEach-Object { "{0,-22} : {1}" -f $_.Key, $_.Value }

  if ((Get-ChildItem -Path $RunsDir -Filter "*.json").Count -ge 2) {
    Write-Host "
[5/5] Auto-comparing against previous run..." -ForegroundColor Cyan
    Compare-Bench
  }
}

function Compare-Bench {
  $files = Get-ChildItem -Path $RunsDir -Filter "*.json" | Sort-Object LastWriteTime -Descending
  if (!$Before -or !$After) {
    if ($files.Count -lt 2) { Write-Host "Need at least 2 runs in $RunsDir to compare." -ForegroundColor Yellow; return }
    $AfterFile  = $files[0].FullName
    $BeforeFile = $files[1].FullName
  } else {
    $BeforeFile = Resolve-RunFile $Before
    $AfterFile  = Resolve-RunFile $After
    if (!$BeforeFile -or !$AfterFile) { Write-Host "Could not match -Before/-After run files in $RunsDir." -ForegroundColor Red; return }
  }

  $b = Get-Content $BeforeFile -Raw | ConvertFrom-Json
  $a = Get-Content $AfterFile  -Raw | ConvertFrom-Json

  $rules = [ordered]@{
    PC_DL_MBPS           = @{ dir="higher"; tol=15.0 }
    PC_UL_MBPS           = @{ dir="higher"; tol=15.0 }
    PC_IDLE_PING_MS      = @{ dir="lower";  tol=1.5  }
    PC_DL_BLOAT_MS       = @{ dir="lower";  tol=2.0  }
    PC_UL_BLOAT_MS       = @{ dir="lower";  tol=2.0  }
    PC_LOSS_PCT          = @{ dir="lower";  tol=0.01 }
    ORACLE_IDLE_RTT_MS   = @{ dir="lower";  tol=2.0  }
    ORACLE_IDLE_IPDV_MS  = @{ dir="lower";  tol=0.5  }
    ORACLE_IDLE_LOSS_PCT = @{ dir="lower";  tol=0.01 }
    ORACLE_LOAD_RTT_MS   = @{ dir="lower";  tol=3.0  }
    ORACLE_LOAD_MED_MS   = @{ dir="lower";  tol=2.0  }
    LOAD_SOFTIRQ_PCT     = @{ dir="lower";  tol=5.0  }
    TEMP_LOAD_C          = @{ dir="lower";  tol=3.0  }
    ORACLE_LOAD_IPDV_MS  = @{ dir="lower";  tol=1.0  }
    ORACLE_LOAD_LOSS_PCT = @{ dir="lower";  tol=0.30 }
    WAN_CF_AVG_MS        = @{ dir="lower";  tol=0.5  }
    WAN_V6_AVG_MS        = @{ dir="lower";  tol=1.0  }
    WIFI_AVG_MS          = @{ dir="lower";  tol=1.5  }
    WIFI_MAX_MS          = @{ dir="lower";  tol=5.0  }
    WIFI_LOSS_PCT        = @{ dir="lower";  tol=0.01 }
    WIFI_5G_WIDTH_MHZ    = @{ dir="higher"; tol=1.0  }
    PCVR_UDP_MBPS        = @{ dir="higher"; tol=5.0  }
    PCVR_UDP_JIT_MS      = @{ dir="lower";  tol=0.2  }
    PCVR_UDP_LOSS_PCT    = @{ dir="lower";  tol=0.01 }
    TEMP_MAX_C           = @{ dir="lower";  tol=3.0  }
    MEM_AVAIL_MB         = @{ dir="higher"; tol=8.0  }
    MEM_SLAB_MB          = @{ dir="lower";  tol=5.0  }
    MEM_SUNREC_MB        = @{ dir="lower";  tol=5.0  }
    WAN_ERRORS           = @{ dir="lower";  tol=0.5  }
    KERN_ALERTS          = @{ dir="lower";  tol=0.5  }
    V6_GW_OK             = @{ dir="higher"; tol=0.5  }
    CAKE_MQ_OK           = @{ dir="higher"; tol=0.5  }
    NFT_CS4_OK           = @{ dir="higher"; tol=0.5  }
    IRQ_TXCMPL_OK        = @{ dir="higher"; tol=0.5  }
    AGH_UP               = @{ dir="higher"; tol=0.5  }
    WAN_SPEED_MBPS       = @{ dir="higher"; tol=1.0  }
    WG0_UP               = @{ dir="higher"; tol=0.5  }
  }

  Write-Host "`nBEFORE: $($b.REVISION) ($($b.LABEL)) -> $BeforeFile" -ForegroundColor Yellow
  Write-Host "AFTER : $($a.REVISION) ($($a.LABEL)) -> $AfterFile`n" -ForegroundColor Cyan

  $better = @(); $worse = @()
  "{0,-22} {1,10} {2,10} {3,10}  {4}" -f "METRIC", "BEFORE", "AFTER", "DELTA", "VERDICT"
  "{0,-22} {1,10} {2,10} {3,10}  {4}" -f "----------------------", "----------", "----------", "----------", "-------"

  foreach ($k in $rules.Keys) {
    $bv = $b.$k; $av = $a.$k
    if ($null -eq $bv -or $null -eq $av -or $bv -eq -1 -or $av -eq -1) { continue }
    $delta = [math]::Round(([double]$av - [double]$bv), 2)
    $tol = $rules[$k].tol
    $status = "SAME"; $color = "Gray"

    if ($rules[$k].dir -eq "lower") {
      if ($delta -lt -$tol) { $status = "BETTER"; $color = "Green"; $better += "$k ($bv -> $av)" }
      elseif ($delta -gt $tol) { $status = "WORSE"; $color = "Red"; $worse += "$k ($bv -> $av)" }
    } else {
      if ($delta -gt $tol) { $status = "BETTER"; $color = "Green"; $better += "$k ($bv -> $av)" }
      elseif ($delta -lt -$tol) { $status = "WORSE"; $color = "Red"; $worse += "$k ($bv -> $av)" }
    }

    $sign = if ($delta -gt 0) { "+$delta" } else { "$delta" }
    Write-Host ("{0,-22} {1,10} {2,10} {3,10}  {4}" -f $k, $bv, $av, $sign, $status) -ForegroundColor $color
  }

  # String state drift checks
  foreach ($sk in @("TS_ORACLE_PATH","CPU_GOV","CAKE_DL","CAKE_UL","AQL_PHY1")) {
    if ($b.$sk -and $a.$sk -and ($b.$sk -ne $a.$sk)) {
      Write-Host ("{0,-22} {1,10} {2,10} {3,10}  {4}" -f $sk, $b.$sk, $a.$sk, "CHANGED", "CHECK") -ForegroundColor Yellow
      if ($sk -eq "TS_ORACLE_PATH" -and $a.$sk -notmatch "direct") { $worse += "$sk ($($b.$sk) -> $($a.$sk))" }
    }
  }

  Write-Host ""
  if ($better.Count -gt 0) { Write-Host "IMPROVED ($($better.Count)): $($better -join ', ')" -ForegroundColor Green }
  if ($worse.Count  -gt 0) { Write-Host "REGRESSED ($($worse.Count)): $($worse -join ', ')" -ForegroundColor Red }
  if ($worse.Count -eq 0)  { Write-Host "OVERALL VERDICT: PASS (No regressions detected)" -ForegroundColor Green }
  else                     { Write-Host "OVERALL VERDICT: CHECK REGRESSIONS ABOVE (inspect raw .log in $RunsDir)" -ForegroundColor Red }
}

switch ($Action) {
  "Run"     { Invoke-Bench }
  "Compare" { Compare-Bench }
  "List"    { Get-ChildItem -Path $RunsDir -Filter "*.json" | Sort-Object LastWriteTime -Descending | Select-Object Name, LastWriteTime | Format-Table -AutoSize }
  "Check"   { Invoke-Check }
}


