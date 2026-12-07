# test/sync_harness/keep_awake.ps1 - started by claude_test_marathon.bat
# Keeps Windows from sleeping while the seats test runs (flutter_tester processes).
# On 2026-12-05 the PC slept 87 minutes in the middle of the full run and broke it.
# Exits by itself 3 minutes after the last flutter_tester process ends.
# Does not stop the screen from turning off, and closing a laptop lid still sleeps.
$log = Join-Path $PSScriptRoot '..\..\test_results\keep_awake.log'
function Log($t) { try { Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t) } catch {} }
Log 'started'
$sig = '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'
try { $k = Add-Type -MemberDefinition $sig -Name Awake -Namespace SeatsTest -PassThru -ErrorAction Stop }
catch { Log ('FAILED: ' + $_); exit 1 }
$keep = [uint32]2147483649   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
$done = [uint32]2147483648   # ES_CONTINUOUS (back to normal)
$started = Get-Date
$idle = 0
$beat = 0
while ($true) {
  $r = $k::SetThreadExecutionState($keep)
  if ($r -eq 0) { Log 'SetThreadExecutionState returned 0 (refused)' }
  $beat++
  if ($beat % 20 -eq 1) { Log 'awake request active' }   # every 10 minutes: a gap here = the PC slept anyway
  Start-Sleep -Seconds 30
  $p = Get-Process flutter_tester -ErrorAction SilentlyContinue
  if ($p) { $idle = 0 }
  elseif (((Get-Date) - $started).TotalMinutes -gt 10) { $idle++ }
  if ($idle -ge 6) { break }
}
[void]$k::SetThreadExecutionState($done)
Log 'stopped (no flutter_tester for 3 minutes)'
