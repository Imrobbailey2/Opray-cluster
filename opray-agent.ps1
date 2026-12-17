# ==============================================================
# Opray Cluster - Windows agent (head and workers)
# Run at boot by the \Opray\OprayAgent scheduled task, as the Windows
# account that owns the WSL distro (stored password on UF machines;
# see -StorePassword in provision-ray-worker-windows.ps1).
#
# 1. Keeps one WSL session open so the distro (and systemd, which runs
#    Ray) doesn't shut down when nobody is logged in.
# 2. Pause/resume: while C:\ProgramData\Opray-cluster\paused exists,
#    the Ray service is stopped; when it's removed, it's started again.
#    The Pause button (ray-worker-notify.ps1) creates the flag; the
#    lock/sign-out task (ray-worker-resume.ps1) removes it.
# Never touches MediaVault's ray-head.service.
# ==============================================================
param(
    [string]$Distro  = "Ubuntu",
    [ValidateSet("ray-worker", "opray-head")]
    [string]$Service = "ray-worker",
    [string]$DataDir = "C:\ProgramData\Opray-cluster"
)

$flag = Join-Path $DataDir "paused"
$log  = Join-Path $DataDir "agent.log"

function Write-AgentLog([string]$Message) {
    if ((Test-Path $log) -and ((Get-Item $log).Length -gt 1MB)) {
        Move-Item $log "$log.old" -Force
    }
    "$(Get-Date -Format s) $Message" | Out-File -Append -Encoding utf8 $log
}

function Invoke-Systemctl([string]$Action) {
    & wsl.exe -d $Distro -u root -e systemctl $Action $Service 2>&1 | Out-Null
    Write-AgentLog "systemctl $Action $Service (exit $LASTEXITCODE)"
}

# A pause doesn't survive a reboot.
Remove-Item $flag -ErrorAction SilentlyContinue
Write-AgentLog "agent start: distro=$Distro service=$Service user=$env:USERNAME"

$keepAlive = $null
$paused    = $false

while ($true) {
    if ($null -eq $keepAlive -or $keepAlive.HasExited) {
        $keepAlive = Start-Process -FilePath "wsl.exe" `
            -ArgumentList "-d", $Distro, "-u", "root", "-e", "sleep", "infinity" `
            -WindowStyle Hidden -PassThru
        Write-AgentLog "keep-alive WSL session started (pid $($keepAlive.Id))"
        Start-Sleep -Seconds 10
        if (-not $paused) { Invoke-Systemctl "start" }
    }

    # Only workers pause. On the head the flag is ignored.
    $wantPaused = ($Service -eq "ray-worker") -and (Test-Path $flag)
    if ($wantPaused -and -not $paused) {
        Invoke-Systemctl "stop"
        $paused = $true
    } elseif (-not $wantPaused -and $paused) {
        Invoke-Systemctl "start"
        $paused = $false
    }

    Start-Sleep -Seconds 15
}
