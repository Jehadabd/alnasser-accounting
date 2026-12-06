# test/sync_harness/keep_awake.ps1 - started by claude_test_marathon.bat
# Keeps Windows from sleeping while the seats test runs (flutter_tester processes).
# On 2026-12-05 the PC slept 87 minutes in the middle of the full run and broke it.
# Exits by itself 3 minutes after the last flutter_tester process ends.
# Does not stop the screen from turning off, and closing a laptop lid still sleeps.
$sig = '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'
$k = Add-Type -MemberDefinition $sig -Name Awake -Namespace SeatsTest -PassThru
$keep = [uint32]2147483649   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
$done = [uint32]2147483648   # ES_CONTINUOUS (back to normal)
$started = Get-Date
$idle = 0
while ($true) {
  [void]$k::SetThreadExecutionState($keep)
  Start-Sleep -Seconds 30
  $p = Get-Process flutter_tester -ErrorAction SilentlyContinue
  if ($p) { $idle = 0 }
  elseif (((Get-Date) - $started).TotalMinutes -gt 10) { $idle++ }
  if ($idle -ge 6) { break }
}
[void]$k::SetThreadExecutionState($done)
