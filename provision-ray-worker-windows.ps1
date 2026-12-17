# ==============================================================
# Opray Cluster - Windows Worker Provisioning Script
# "Insomnia" mode: machine stays awake and joins the cluster
# at boot even when no user is logged in.
#
# Run in PowerShell (Admin), signed in as the Windows account that
# owns the WSL distro (the account whose Ubuntu runs Ray).
#   Worker:  .\provision-ray-worker-windows.ps1 -StorePassword
#   Head:    .\provision-ray-worker-windows.ps1 -Role Head -StorePassword
# -StorePassword: the agent runs with your stored Windows password, so it
# works with nobody signed in. Needed on UF domain machines, where the
# password-less S4U logon is refused (error 0x8007052E). You type the
# password into a Windows credential prompt; it goes to Task Scheduler
# only. When your password changes, rerun with -StorePassword.
# ==============================================================
param(
    [ValidateSet("Worker", "Head")]
    [string]$Role           = "Worker",
    [string]$Distro         = "Ubuntu",
    [string]$WSL2MemoryGB   = "16GB",   # Tune to machine RAM
    [int]   $WSL2Processors = 12,       # Reserve cores for Ray
    [switch]$StorePassword
)

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this from an elevated (Admin) PowerShell." -ForegroundColor Red; exit 1 }

# WSL distros belong to a Windows account; the agent task runs as this one.
$Owner   = "$env:USERDOMAIN\$env:USERNAME"
$Service = if ($Role -eq "Head") { "opray-head" } else { "ray-worker" }

Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host "  Opray Cluster - Windows Worker Provisioning  " -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host ""

# -- 1/5 Insomnia Power Profile --------------------------------
Write-Host "[ 1/5 ] Configuring Insomnia power profile..." -ForegroundColor Yellow

powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
powercfg /change disk-timeout-ac 0
powercfg /change monitor-timeout-ac 60
powercfg /h off

Write-Host "  OK  Sleep disabled (AC power)" -ForegroundColor Green
Write-Host "  OK  Hibernate disabled (AC power)" -ForegroundColor Green
Write-Host "  OK  Disk timeout disabled (AC power)" -ForegroundColor Green
Write-Host "  OK  Monitor timeout set to 60 minutes" -ForegroundColor Green
Write-Host "  OK  Hibernate file removed" -ForegroundColor Green

# -- 2/5 Defer Windows Update Auto-Restart ---------------------
Write-Host ""
Write-Host "[ 2/5 ] Deferring Windows Update auto-restarts..." -ForegroundColor Yellow

$wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
if (-not (Test-Path $wuPath)) {
    New-Item -Path $wuPath -Force | Out-Null
}
Set-ItemProperty -Path $wuPath -Name "NoAutoRebootWithLoggedOnUsers" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $wuPath -Name "AUOptions"                     -Value 4 -Type DWord -Force

Write-Host "  OK  NoAutoRebootWithLoggedOnUsers = 1" -ForegroundColor Green
Write-Host "  OK  AUOptions = 4 (notify only, no auto-install)" -ForegroundColor Green

# -- 3/5 WSL2 Mirrored Networking ------------------------------
Write-Host ""
Write-Host "[ 3/5 ] Configuring WSL2 networking and resources..." -ForegroundColor Yellow

@"
[wsl2]
memory=$WSL2MemoryGB
processors=$WSL2Processors
networkingMode=mirrored
autoProxy=true
kernelCommandLine=systemd.unified_cgroup_hierarchy=1
dnsTunneling=true
"@ | Set-Content "$env:USERPROFILE\.wslconfig"

Write-Host "  OK  .wslconfig written to $env:USERPROFILE\.wslconfig" -ForegroundColor Green
Write-Host "  OK  memory=$WSL2MemoryGB, processors=$WSL2Processors" -ForegroundColor Green
Write-Host "  OK  networkingMode=mirrored (WSL2 shares the Windows LAN IP)" -ForegroundColor Green

# -- 4/5 Windows Firewall Rules --------------------------------
Write-Host ""
Write-Host "[ 4/5 ] Creating Ray firewall rules..." -ForegroundColor Yellow

$ports = @(
    @{Name="Opray-GCS";         Port=6379},
    @{Name="Opray-Dashboard";   Port=8265},
    @{Name="Opray-Client";      Port=10001},
    @{Name="Opray-ObjManager";  Port=10002},
    @{Name="Opray-NodeManager"; Port=20001}
)

foreach ($p in $ports) {
    $existing = Get-NetFirewallRule -DisplayName $p.Name -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "  --  Rule already exists: $($p.Name)" -ForegroundColor Gray
    } else {
        New-NetFirewallRule `
            -DisplayName $p.Name `
            -Direction Inbound `
            -Protocol TCP `
            -LocalPort $p.Port `
            -Action Allow `
            -Profile Any `
            -Enabled True | Out-Null
        Write-Host "  OK  $($p.Name) port $($p.Port)" -ForegroundColor Green
    }
}

$existingRange = Get-NetFirewallRule -DisplayName "Opray-WorkerRange" -ErrorAction SilentlyContinue
if ($existingRange) {
    Write-Host "  --  Rule already exists: Opray-WorkerRange" -ForegroundColor Gray
} else {
    New-NetFirewallRule `
        -DisplayName "Opray-WorkerRange" `
        -Direction Inbound `
        -Protocol TCP `
        -LocalPort 20002-20100 `
        -Action Allow `
        -Profile Any `
        -Enabled True | Out-Null
    Write-Host "  OK  Opray-WorkerRange ports 20002-20100" -ForegroundColor Green
}

# -- 5/5 Scheduled Tasks and Helper Scripts --------------------
Write-Host ""
Write-Host "[ 5/5 ] Creating scheduled tasks and helper scripts ($Role, owner $Owner)..." -ForegroundColor Yellow

$dataDir = "C:\ProgramData\Opray-cluster"
if (-not (Test-Path $dataDir)) {
    New-Item -ItemType Directory -Path $dataDir | Out-Null
    Write-Host "  OK  Created $dataDir" -ForegroundColor Green
}
# Any signed-in user may pause (create the flag file); SYSTEM resumes.
icacls $dataDir /grant "*S-1-5-32-545:(OI)(CI)M" | Out-Null
Write-Host "  OK  Users may create the pause flag in $dataDir" -ForegroundColor Green

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$helpers = @("opray-agent.ps1")
if ($Role -eq "Worker") { $helpers += @("ray-worker-notify.ps1", "ray-worker-resume.ps1") }
foreach ($file in $helpers) {
    $src = Join-Path $scriptDir $file
    $dst = Join-Path $dataDir $file
    if (Test-Path $src) {
        Copy-Item $src $dst -Force
        Write-Host "  OK  Copied $file to $dataDir" -ForegroundColor Green
    } else {
        # Script was downloaded on its own (README flow): fetch the helper from the same repo.
        $url = "https://raw.githubusercontent.com/Imrobbailey2/Opray-cluster/main/$file"
        try {
            Invoke-WebRequest -Uri $url -OutFile $dst -UseBasicParsing
            Write-Host "  OK  Downloaded $file to $dataDir" -ForegroundColor Green
        } catch {
            Write-Host "  FAIL Couldn't get $file ($url). Run this from a clone of the repo." -ForegroundColor Red
            exit 1
        }
    }
}

# Old task: ran wsl as SYSTEM (which has no distro) and started Ray outside systemd.
# On the head, also remove worker-only tasks left from an earlier worker setup:
# their Pause button must never stop the head.
$staleTasks = @("RayWorkerBoot")
if ($Role -eq "Head") { $staleTasks += @("RayWorkerNotify", "RayWorkerResume") }
foreach ($old in $staleTasks) {
    if (Get-ScheduledTask -TaskPath "\Opray\" -TaskName $old -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskPath "\Opray\" -TaskName $old -Confirm:$false
        Write-Host "  OK  Removed old task \Opray\$old" -ForegroundColor Green
    }
}

# Task a: OprayAgent (distro owner, S4U, AtStartup): keeps WSL alive, applies pause flag
$agentAction = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dataDir\opray-agent.ps1`" -Distro $Distro -Service $Service"

$agentTrigger = New-ScheduledTaskTrigger -AtStartup
$agentTrigger.Delay = "PT60S"

$agentSettings = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit (New-TimeSpan -Hours 0) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable

$existing = Get-ScheduledTask -TaskPath "\Opray\" -TaskName "OprayAgent" -ErrorAction SilentlyContinue
if ($existing) { Unregister-ScheduledTask -TaskPath "\Opray\" -TaskName "OprayAgent" -Confirm:$false }

$agentTask = @{
    TaskName    = "OprayAgent"
    TaskPath    = "\Opray\"
    Action      = $agentAction
    Trigger     = $agentTrigger
    Settings    = $agentSettings
    Description = "Opray: keeps WSL running so systemd runs $Service; applies pause/resume"
}
if ($StorePassword) {
    $cred = Get-Credential -UserName $Owner -Message "Windows password for $Owner. Task Scheduler stores it so the Opray agent runs with nobody signed in."
    if ($null -eq $cred) { Write-Host "  FAIL No credentials entered." -ForegroundColor Red; exit 1 }
    Register-ScheduledTask @agentTask -User $cred.UserName -Password $cred.GetNetworkCredential().Password -RunLevel Limited | Out-Null
    $cred = $null
    $logonNote = "stored password"
} else {
    $agentPrincipal = New-ScheduledTaskPrincipal -UserId $Owner -LogonType S4U -RunLevel Limited
    Register-ScheduledTask @agentTask -Principal $agentPrincipal | Out-Null
    $logonNote = "S4U, no stored password"
    Write-Host "  NOTE On a domain that refuses S4U (UF does), this task can't start. Rerun with -StorePassword." -ForegroundColor Yellow
}
Write-Host "  OK  Task created: \Opray\OprayAgent (runs as $Owner, $logonNote, service $Service)" -ForegroundColor Green

if ($Role -eq "Worker") {
    # Task b: RayWorkerNotify (Users, AtLogon): dialog with Pause button
    $notifyAction = New-ScheduledTaskAction `
        -Execute "powershell.exe" `
        -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dataDir\ray-worker-notify.ps1`""
    $notifyTrigger = New-ScheduledTaskTrigger -AtLogOn
    $notifySettings = New-ScheduledTaskSettingsSet `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 2) `
        -StartWhenAvailable
    $notifyPrincipal = New-ScheduledTaskPrincipal `
        -GroupId "BUILTIN\Users" `
        -RunLevel Limited

    $existing = Get-ScheduledTask -TaskPath "\Opray\" -TaskName "RayWorkerNotify" -ErrorAction SilentlyContinue
    if ($existing) { Unregister-ScheduledTask -TaskPath "\Opray\" -TaskName "RayWorkerNotify" -Confirm:$false }
    Register-ScheduledTask `
        -TaskName "RayWorkerNotify" `
        -TaskPath "\Opray\" `
        -Action $notifyAction `
        -Trigger $notifyTrigger `
        -Settings $notifySettings `
        -Principal $notifyPrincipal `
        -Description "Opray: tells the signed-in user this machine is a cluster worker; offers Pause" | Out-Null
    Write-Host "  OK  Task created: \Opray\RayWorkerNotify" -ForegroundColor Green

    # Task c: RayWorkerResume (SYSTEM, Winlogon Event 7002): removes the pause flag
    $resumeAction = New-ScheduledTaskAction `
        -Execute "powershell.exe" `
        -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$dataDir\ray-worker-resume.ps1`""
    $resumeTrigger = New-CimInstance -ClassName MSFT_TaskEventTrigger `
        -Namespace Root/Microsoft/Windows/TaskScheduler `
        -ClientOnly `
        -Property @{
            Enabled      = $true
            Subscription = "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='Microsoft-Windows-Winlogon'] and EventID=7002]]</Select></Query></QueryList>"
        }
    $resumeSettings = New-ScheduledTaskSettingsSet `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
        -StartWhenAvailable
    $resumePrincipal = New-ScheduledTaskPrincipal `
        -UserId "SYSTEM" `
        -LogonType ServiceAccount `
        -RunLevel Highest

    $existing = Get-ScheduledTask -TaskPath "\Opray\" -TaskName "RayWorkerResume" -ErrorAction SilentlyContinue
    if ($existing) { Unregister-ScheduledTask -TaskPath "\Opray\" -TaskName "RayWorkerResume" -Confirm:$false }
    Register-ScheduledTask `
        -TaskName "RayWorkerResume" `
        -TaskPath "\Opray\" `
        -Action $resumeAction `
        -Trigger $resumeTrigger `
        -Settings $resumeSettings `
        -Principal $resumePrincipal `
        -Description "Opray: resumes the Ray worker after the user locks the screen or signs out" | Out-Null
    Write-Host "  OK  Task created: \Opray\RayWorkerResume" -ForegroundColor Green
}

# -- Summary ---------------------------------------------------
Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host "  Provisioning Complete ($Role)                 " -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Power:     Insomnia mode active (no sleep/hibernate)" -ForegroundColor White
Write-Host "  Updates:   Windows Update auto-restart deferred" -ForegroundColor White
Write-Host "  Network:   WSL2 mirrored networking + DNS tunneling ($WSL2MemoryGB RAM, $WSL2Processors cores)" -ForegroundColor White
Write-Host "  Firewall:  Ray ports open (All profiles)" -ForegroundColor White
Write-Host "  Agent:     \Opray\OprayAgent keeps $Distro running for $Service (as $Owner)" -ForegroundColor White
Write-Host ""
Write-Host "  Next steps:" -ForegroundColor Yellow
Write-Host "    1. Restart WSL2:" -ForegroundColor White
Write-Host "       wsl --shutdown" -ForegroundColor Gray
if ($Role -eq "Worker") {
    Write-Host "    2. Open Ubuntu and run (LAN only; no Tailscale needed):" -ForegroundColor White
    Write-Host "       git clone https://github.com/Imrobbailey2/Opray-cluster.git" -ForegroundColor Gray
    Write-Host "       bash Opray-cluster/provision-ray-worker.sh <head-host>" -ForegroundColor Gray
} else {
    Write-Host "    2. Open Ubuntu and run, from the repo clone:" -ForegroundColor White
    Write-Host "       bash install-head-service.sh" -ForegroundColor Gray
}
Write-Host "    3. Reboot, or start the agent now:" -ForegroundColor White
Write-Host "       Start-ScheduledTask -TaskPath '\Opray\' -TaskName OprayAgent" -ForegroundColor Gray
Write-Host ""
