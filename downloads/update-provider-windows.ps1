# svitlo-provider -- Windows updater for an EXISTING, approved provider node.
#
# Run in a normal PowerShell window (not Administrator):
#   irm https://www.svitlochain.com/downloads/update-provider-windows.ps1 | iex
#
# What it does:
#   1. Asks for your gated-download login (email + password) and downloads the
#      current svitlo-provider.exe, gpu_kernel_worker.exe and
#      svitlo_train_worker.py; their sizes are checked against what the
#      orchestrator publishes, so a stale cached copy is refused.
#   2. Finds your existing provider wallet (the key the orchestrator knows).
#      It never creates or changes a wallet.
#   3. Stops the old provider, installs everything into %USERPROFILE%\.svitlo\bin
#      (old files kept in bin\backup-<time>), renames every other copy of
#      svitlo-provider.exe so an old build cannot be started by mistake.
#   4. Sets up a restarting launcher + a Startup-folder entry (start at logon,
#      restart on exit, no Administrator needed) -- this is what lets the
#      provider update itself from now on.
#   5. Starts it and waits for "Registered as provider".
# If anything is missing or wrong it stops before changing anything it cannot undo.

& {
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$NodeUrl  = "https://rpc.svitlochain.com"
$GateUrl  = "https://api.svitlochain.com/gated"
$TaskName = "SvitloProvider"
$InstallDir = Join-Path $env:USERPROFILE ".svitlo"
$BinDir   = Join-Path $InstallDir "bin"
$LogDir   = Join-Path $InstallDir "logs"
$Stamp    = Get-Date -Format "yyyyMMdd-HHmmss"
$Tmp      = Join-Path $env:TEMP "svitlo-update-$Stamp"

function Step($m) { Write-Host ""; Write-Host "== $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "   [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "   [!]  $m" -ForegroundColor Yellow }
function Die($m)  { throw "SVITLO-STOP: $m" }

# rpc.svitlochain.com through curl.exe: the one HTTP client proven to work
# against it on Windows (WINDOWS_PROVIDER_JOURNEY.md).
function Get-Json($url) {
    $raw = & curl.exe -sS --max-time 20 $url
    if ($LASTEXITCODE -ne 0 -or -not $raw) { Die "Cannot reach $url (curl exit $LASTEXITCODE)." }
    return ($raw | Out-String | ConvertFrom-Json)
}
function Get-PubKey($path) {
    try { return ([string](Get-Content $path -Raw | ConvertFrom-Json).publicKey).ToLower() } catch { return "" }
}
function Test-Exe($path) {
    $b = [System.IO.File]::ReadAllBytes($path)
    return ($b.Length -gt 100000 -and $b[0] -eq 0x4D -and $b[1] -eq 0x5A)
}

try {
    if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { Die "curl.exe not found (ships with Windows 10 1803+/11)." }

    # --- 1. What the orchestrator says is current + which keys it knows ---
    Step "1/7 Asking the orchestrator for the current versions"
    $verProvider = Get-Json "$NodeUrl/orchestrator/provider/version?platform=windows"
    $verWorker   = Get-Json "$NodeUrl/orchestrator/provider/version?platform=train-worker"
    $nodes       = Get-Json "$NodeUrl/orchestrator/nodes/list"
    $nodeList    = if ($nodes.nodes) { $nodes.nodes } else { $nodes }
    $knownKeys   = @($nodeList | ForEach-Object { ([string]$_.pubkey_hex).ToLower() } | Where-Object { $_ })
    Ok "provider $($verProvider.size_bytes) bytes, train worker $($verWorker.size_bytes) bytes, $($knownKeys.Count) node key(s) known"

    # --- 2. Find the wallet (before stopping anything) ---
    Step "2/7 Finding your provider wallet"
    $running = @(Get-CimInstance Win32_Process -Filter "Name='svitlo-provider.exe'" -ErrorAction SilentlyContinue)
    $cands = @()
    foreach ($p in $running) {
        Write-Host "   running now: $($p.ExecutablePath)"
        if ($p.CommandLine -match '--wallet\s+"?([^"]+?\.json)"?(\s|$)') {
            $w = $Matches[1]
            if (-not [System.IO.Path]::IsPathRooted($w)) { $w = Join-Path (Split-Path $p.ExecutablePath) $w }
            $cands += $w
        }
    }
    $cands += Get-ChildItem -Path $env:USERPROFILE -Recurse -Filter "provider-wallet*.json" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\AppData\\|\\backup-' } | ForEach-Object { $_.FullName }
    $wallets = @()
    foreach ($w in ($cands | Where-Object { $_ } | Select-Object -Unique)) {
        if (-not (Test-Path $w)) { continue }
        $pk = Get-PubKey $w
        if (-not $pk) { continue }
        $known = $knownKeys -contains $pk
        Write-Host ("   wallet: {0}  key {1}...{2}" -f $w, $pk.Substring(0, 8), $(if ($known) { "  (known to the orchestrator)" } else { "" }))
        $wallets += [pscustomobject]@{ Path = $w; Key = $pk; Known = $known }
    }
    $pick = @($wallets | Where-Object { $_.Known })
    if ($pick.Count -eq 0) {
        $distinct = @($wallets | Select-Object -ExpandProperty Key -Unique)
        if ($distinct.Count -eq 1) { $pick = @($wallets[0]); Warn "key not in the current node list -- using the only key found on this PC" }
    }
    if (@($pick | Select-Object -ExpandProperty Key -Unique).Count -ne 1) {
        Die "Could not tell which provider wallet is the approved one. Do NOT create a new wallet -- send this screen to the Svitlo team."
    }
    $wallet = $pick[0].Path; $walletKey = $pick[0].Key
    Ok "using wallet $wallet (key $($walletKey.Substring(0,8))...)"

    # --- 3. Log in to the gated downloads and fetch the files ---
    Step "3/7 Downloading the new files (gated login)"
    $email = Read-Host "   Email for api.svitlochain.com/gated"
    $sec = Read-Host "   Password" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { $pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    $login = Invoke-WebRequest -UseBasicParsing -Uri "$GateUrl/login" -Method Post -Body @{ email = $email.Trim(); password = $pw } -SessionVariable gate
    $pw = $null
    if ($login.Content -match 'Incorrect email or password|Too many failed') { Die "Login failed: wrong email/password (or too many attempts -- wait 15 min)." }
    New-Item -ItemType Directory -Force -Path $Tmp | Out-Null
    $files = @(
        @{ Slug = "provider-windows";   Name = "svitlo-provider.exe";    Size = [int64]$verProvider.size_bytes; Exe = $true },
        @{ Slug = "gpu-worker-windows"; Name = "gpu_kernel_worker.exe";  Size = 0;                              Exe = $true },
        @{ Slug = "train-worker";       Name = "svitlo_train_worker.py"; Size = [int64]$verWorker.size_bytes;   Exe = $false }
    )
    foreach ($f in $files) {
        $out = Join-Path $Tmp $f.Name
        Invoke-WebRequest -UseBasicParsing -Uri "$GateUrl/file/$($f.Slug)" -WebSession $gate -OutFile $out
        $len = (Get-Item $out).Length
        if ($f.Exe -and -not (Test-Exe $out)) { Die "$($f.Name): not a Windows program (login expired or error page). Run again." }
        if (-not $f.Exe -and (Get-Content $out -TotalCount 1) -match '<html|<!DOCTYPE') { Die "$($f.Name): got a web page instead of the file. Run again." }
        if ($f.Size -gt 0 -and $len -ne $f.Size) { Die "$($f.Name): $len bytes, orchestrator publishes $($f.Size) -- stale copy. Wait a few minutes and run again." }
        Ok "$($f.Name) ($len bytes)"
    }

    # --- 4. Stop the old provider ---
    Step "4/7 Stopping the old provider"
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*run-provider.cmd*' } |
        ForEach-Object { Invoke-CimMethod -InputObject $_ -MethodName Terminate | Out-Null }
    Get-Process svitlo-provider -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
    if (Get-Process svitlo-provider -ErrorAction SilentlyContinue) { Die "svitlo-provider is still running -- close its window and run again." }
    Ok "stopped"

    # --- 5. Install into .svitlo\bin, retire other copies ---
    Step "5/7 Installing into $BinDir"
    New-Item -ItemType Directory -Force -Path $BinDir, $LogDir | Out-Null
    $backup = Join-Path $BinDir "backup-$Stamp"
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    foreach ($n in "svitlo-provider.exe", "gpu_kernel_worker.exe", "svitlo_train_worker.py", "provider-wallet.json", "run-provider.cmd") {
        $p = Join-Path $BinDir $n
        if (Test-Path $p) { Copy-Item $p $backup -Force }
    }
    Remove-Item (Join-Path $BinDir "svitlo-provider.exe.new") -ErrorAction SilentlyContinue
    foreach ($f in $files) { Copy-Item (Join-Path $Tmp $f.Name) (Join-Path $BinDir $f.Name) -Force }
    $binWallet = Join-Path $BinDir "provider-wallet.json"
    if ((Resolve-Path $wallet).Path -ne $binWallet) { Copy-Item $wallet $binWallet -Force }
    if ((Get-PubKey $binWallet) -ne $walletKey) { Die "Wallet copy check failed." }
    Get-ChildItem $BinDir -File | Unblock-File
    Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
    Ok "installed (previous files in $backup)"
    Get-ChildItem -Path $env:USERPROFILE -Recurse -Filter "svitlo-provider.exe" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.DirectoryName -ne $BinDir -and $_.FullName -notmatch '\\backup-' } |
        ForEach-Object { Rename-Item $_.FullName "svitlo-provider.exe.old-$Stamp"; Ok "old copy retired: $($_.FullName)" }

    # --- 6. Launcher + auto-start (no Administrator needed) ---
    # The launcher loops: whenever the provider exits (including a self-update,
    # which on Windows stages svitlo-provider.exe.new and exits) it swaps in the
    # staged build and starts it again a minute later. Auto-start at logon is a
    # small .cmd in the user's Startup folder. (A Scheduled Task with an AtLogOn
    # trigger needs Administrator -- "Access is denied" for a normal user.)
    Step "6/7 Setting up auto-start"
    try { Add-MpPreference -ExclusionPath $InstallDir -ErrorAction Stop; Ok "Defender exclusion added" }
    catch { Warn "Defender exclusion not added (needs Administrator) -- only matters if you see 'os error 10013'." }
    try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop; Ok "old Scheduled Task removed" } catch { }
    $launcher = Join-Path $BinDir "run-provider.cmd"
    @"
@echo off
title Svitlo Provider
:loop
tasklist /FI "IMAGENAME eq svitlo-provider.exe" 2>nul | find /I "svitlo-provider.exe" >nul && exit /b 0
if exist "$BinDir\svitlo-provider.exe.new" (
    move /y "$BinDir\svitlo-provider.exe.new" "$BinDir\svitlo-provider.exe" >> "$LogDir\provider.log" 2>&1
)
"$BinDir\svitlo-provider.exe" start --node "$NodeUrl" --wallet "$binWallet" >> "$LogDir\provider.log" 2>&1
echo %date% %time% provider exited, restarting in 60 s >> "$LogDir\provider.log"
timeout /t 60 /nobreak >nul
goto loop
"@ | Out-File -FilePath $launcher -Encoding ascii
    $startup = [Environment]::GetFolderPath("Startup")
    "@echo off`r`nstart `"Svitlo Provider`" /min `"$launcher`"`r`n" |
        Out-File -FilePath (Join-Path $startup "svitlo-provider.cmd") -Encoding ascii
    Ok "auto-start at logon: $startup\svitlo-provider.cmd"

    # --- 7. Start and confirm ---
    Step "7/7 Starting"
    $log = Join-Path $LogDir "provider.log"
    $before = if (Test-Path $log) { (Get-Item $log).Length } else { 0 }
    Start-Process -FilePath $launcher -WorkingDirectory $BinDir -WindowStyle Minimized
    $new = ""; $registered = $false
    for ($i = 0; $i -lt 12 -and -not $registered; $i++) {
        Start-Sleep -Seconds 5
        if (Test-Path $log) {
            $fs = [System.IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
            [void]$fs.Seek($before, 'Begin')
            $new = (New-Object System.IO.StreamReader($fs)).ReadToEnd(); $fs.Close()
            if ($new -match 'Registered as provider') { $registered = $true }
        }
    }
    Write-Host "   ---- provider.log ----"
    ($new -split "`n") | Select-Object -Last 12 | ForEach-Object { Write-Host "   $_" }
    if (-not $registered) { Die "The provider did not register within 60 s (log above)." }
    Write-Host ""
    Ok "DONE. The provider runs in the minimized 'Svitlo Provider' window and updates itself from now on."
    Write-Host "   Do not close that window (closing it stops the provider). This PowerShell window can be closed."
    Write-Host "   Log: Get-Content -Wait `"$log`""
}
catch {
    Write-Host ""
    $msg = $_.Exception.Message -replace '^SVITLO-STOP: ', ''
    Write-Host "   [X] $msg" -ForegroundColor Red
    Write-Host "   Send a screenshot of this window to the Svitlo team." -ForegroundColor Red
}
}
