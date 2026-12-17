# Registers a Windows Task Scheduler task that runs bin\run_jobs.pl every day.
# Run from PowerShell in the project folder. It does not run anything itself until the task fires.
# Parameters:
#   -PerlPath   Full path to perl.exe (default: perl on PATH)
#   -Time       Daily start time, HH:mm (default 02:00)
#   -TaskName   Task name (default PIMS-DemoJobs)
# To remove the task later: Unregister-ScheduledTask -TaskName PIMS-DemoJobs -Confirm:$false
param(
    [string]$PerlPath = 'perl',
    [string]$Time = '02:00',
    [string]$TaskName = 'PIMS-DemoJobs'
)

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$Script = Join-Path $ProjectRoot 'bin\run_jobs.pl'
if (-not (Test-Path $Script)) { throw "run_jobs.pl not found at $Script" }

$action  = New-ScheduledTaskAction -Execute $PerlPath -Argument "`"$Script`"" -WorkingDirectory $ProjectRoot
$trigger = New-ScheduledTaskTrigger -Daily -At $Time
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Description 'Synthetic demo batch jobs for the property insurance training application' -Force | Out-Null
Write-Output "Registered task '$TaskName' to run daily at $Time."
