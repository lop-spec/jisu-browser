param(
  [Parameter(Mandatory)][string]$Jisu,
  [Parameter(Mandatory)][string]$MiniBlink,
  [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$Jisu = (Resolve-Path -LiteralPath $Jisu).Path
$MiniBlink = (Resolve-Path -LiteralPath $MiniBlink).Path
$fixture = Join-Path $PSScriptRoot 'miniblink-memory-fixture.mjs'
$Output = (New-Item -ItemType Directory -Path $Output -Force).FullName
$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('mb-memory-' + [Guid]::NewGuid().ToString('N')))).FullName
$targetWidth = 1000
$targetHeight = 670
Add-Type -Namespace JisuMeasure -Name NativeWindow -MemberDefinition @'
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
struct Rect { public int left, top, right, bottom; }
[System.Runtime.InteropServices.DllImport("user32.dll")]
static extern bool GetWindowRect(System.IntPtr window, out Rect bounds);
[System.Runtime.InteropServices.DllImport("user32.dll")]
static extern bool SetWindowPos(System.IntPtr window, System.IntPtr order, int x, int y, int width, int height, uint flags);
public static bool AdjustSize(System.IntPtr window, int dx, int dy) {
  Rect rect;
  return window != System.IntPtr.Zero && GetWindowRect(window, out rect) &&
    SetWindowPos(window, System.IntPtr.Zero, 0, 0, rect.right - rect.left + dx, rect.bottom - rect.top + dy, 0x16);
}
'@
function Get-Median($items) {
  $values = @($items | Sort-Object)
  if ($values.Count % 2) { return $values[[int][Math]::Floor($values.Count / 2)] }
  $hi = [int]($values.Count / 2)
  return ($values[$hi - 1] + $values[$hi]) / 2
}
function Wait-ForFile($file, $process) {
  for ($i = 0; $i -lt 160; $i++) {
    if ($process.HasExited) { throw "Process exited ($($process.ExitCode)) before writing $file" }
    if (Test-Path -LiteralPath $file) { return }
    Start-Sleep -Milliseconds 100
  }
  throw "No ready signal: $file"
}
function Sample($process, $profile) {
  $snapshot = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine)
  $ids = [System.Collections.Generic.HashSet[int]]::new()
  [void]$ids.Add($process.Id)
  do {
    $previous = $ids.Count
    foreach ($item in $snapshot) {
      if ($ids.Contains($item.ParentProcessId) -or ($item.Name -ieq 'msedgewebview2.exe' -and $item.CommandLine -and
          $item.CommandLine.IndexOf($profile, [StringComparison]::OrdinalIgnoreCase) -ge 0)) { [void]$ids.Add($item.ProcessId) }
    }
  } while ($ids.Count -ne $previous)
  $processes = @(Get-Process -Id @($ids | ForEach-Object { $_ }) -ErrorAction SilentlyContinue)
  $resident = @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Property IDProcess, WorkingSetPrivate | Where-Object { $ids.Contains($_.IDProcess) })
  if ($resident.Count -ne $processes.Count) { throw 'Process group changed during the memory sample' }
  if ($process.HasExited) { throw 'Browser exited while sampling' }
  [pscustomobject]@{
    count = $processes.Count
    private_mib = [Math]::Round((($processes | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB), 1)
    resident_private_mib = [Math]::Round((($resident | Measure-Object WorkingSetPrivate -Sum).Sum / 1MB), 1)
    working_set_mib = [Math]::Round((($processes | Measure-Object WorkingSet64 -Sum).Sum / 1MB), 1)
    processes = @($processes | ForEach-Object { '{0}:{1}' -f $_.ProcessName,$_.Id })
  }
}
$server = Start-Process -FilePath 'node.exe' -ArgumentList ('"{0}" "{1}"' -f $fixture,$work) -PassThru -NoNewWindow
try {
  $portFile = Join-Path $work 'port.json'
  Wait-ForFile $portFile $server
  $port = [int](Get-Content -LiteralPath $portFile -Raw)
  $url = "http://127.0.0.1:$port/write"
  $rows = @()
  $run = 0
  foreach ($engine in 'WebView2','MiniBlink','MiniBlink','WebView2','WebView2','MiniBlink') {
    $run++
    $profile = Join-Path $work ('profile-' + $run)
    $ready = Join-Path $work ('ready-' + $run + '.json')
    Set-Content -LiteralPath (Join-Path $work 'run.json') -Value $run -Encoding ascii
    if ($engine -eq 'WebView2') {
      $exe = $Jisu
      New-Item -ItemType Directory -Path $profile | Out-Null
      Set-Content -LiteralPath (Join-Path $profile 'jisu-settings.json') -Encoding ascii -Value '{"bookmarkBar":false,"importedDefaultBrowser":true}'
      $line = '--udf "{0}" --metrics "{1}" --no-agent --no-spare --no-activate --bounds 10,10,1024,768 --single-argument {2}' -f $profile,(Join-Path $Output "webview-$run.json"),$url
    } else {
      $exe = $MiniBlink
      $line = '"{0}" "{1}" {2} write' -f (Join-Path (Split-Path -Parent $exe) 'mb132_x64.dll'),$profile,$port
    }
    $p = Start-Process -FilePath $exe -ArgumentList $line -PassThru
    try {
      Wait-ForFile $ready $p
      $page = Get-Content -LiteralPath $ready -Raw | ConvertFrom-Json
      if ($page.dpr -ne '1') { throw "The CI comparison requires 100% display scaling (got DPR $($page.dpr))" }
      $target = "${targetWidth}x${targetHeight}"
      if ($page.size -ne $target) {
        $width, $height = $page.size.Split('x')
        $p.Refresh()
        if (![JisuMeasure.NativeWindow]::AdjustSize($p.MainWindowHandle, ($targetWidth - [int]$width), ($targetHeight - [int]$height))) {
          throw "Could not resize $engine to the shared viewport"
        }
      }
      $aligned = Join-Path $work "ready-$run-$target.json"
      Wait-ForFile $aligned $p
      $page = Get-Content -LiteralPath $aligned -Raw | ConvertFrom-Json
      Start-Sleep -Milliseconds 1000
      $samples = @(for ($i = 0; $i -lt 4; $i++) { Sample $p $profile; Start-Sleep -Milliseconds 700 })
      if ($engine -eq 'WebView2' -and !($samples.processes -match '^msedgewebview2:')) {
        throw 'The WebView2 engine processes were not observed'
      }
      $rows += [pscustomobject]@{
        engine = $engine; run = $run; viewport = $page.size; dpr = $page.dpr
        private_mib = Get-Median $samples.private_mib; resident_private_mib = Get-Median $samples.resident_private_mib; working_set_mib = Get-Median $samples.working_set_mib
        count = Get-Median ($samples | ForEach-Object { $_.count }); samples = $samples
      }
      $rows[-1] | Select-Object engine,run,viewport,private_mib,working_set_mib,count | Format-Table | Out-Host
    } finally {
      if (!$p.HasExited) {
        [void]$p.CloseMainWindow()
        if (!$p.WaitForExit(11000)) { $p.Kill(); [void]$p.WaitForExit(3000) }
      }
    }
  }
  $summary = foreach ($engine in 'WebView2','MiniBlink') {
    $group = @($rows | Where-Object {$_.engine -eq $engine})
    [ordered]@{ engine = $engine; private_mib = Get-Median $group.private_mib; resident_private_mib = Get-Median $group.resident_private_mib; working_set_mib = Get-Median $group.working_set_mib; count = Get-Median ($group | ForEach-Object { $_.count }) }
  }
  [ordered]@{ viewport = $target; profile = 'fresh on every run'; workload = 'single local DOM/canvas page'; summary = @($summary); runs = $rows } |
    ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $Output 'memory.json') -Encoding utf8
  Get-Content -LiteralPath (Join-Path $Output 'memory.json') -Raw | ConvertFrom-Json | Select-Object -ExpandProperty summary | Format-Table | Out-Host
} finally {
  if (!$server.HasExited) { $server.Kill(); [void]$server.WaitForExit(3000) }
}
