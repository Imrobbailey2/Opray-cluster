# ==============================================================
# Opray Cluster - Worker Resume Script
# Triggered by Windows Winlogon Event ID 7002
# (user session disconnect: lock screen or sign out)
# Removes the pause flag; opray-agent.ps1 then restarts ray-worker.
# ==============================================================

$dataDir = "C:\ProgramData\Opray-cluster"
$logFile = Join-Path $dataDir "resume.log"
$flag    = Join-Path $dataDir "paused"

"$(Get-Date -Format s) -- Resume triggered (Winlogon Event 7002)" | Out-File -Append -Encoding utf8 $logFile

if (Test-Path $flag) {
    Remove-Item $flag -Force
    "$(Get-Date -Format s) -- Pause flag removed; agent will restart ray-worker" | Out-File -Append -Encoding utf8 $logFile
}
