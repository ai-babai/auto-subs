param([ValidateSet('short','long')][string]$Case)
$ErrorActionPreference='Stop'
$root=(Get-Location).Path
$out=Join-Path $root 'evidence'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$binary=Join-Path $root 'baseline\portable\autosubs.exe'
$hash=(Get-FileHash -LiteralPath $binary).Hash.ToLower()
if ($hash -ne '041a360456c2dba256851b93bd6b971486492341598f4b5ca66b524b8800b26a') {throw 'Unexpected native executable digest'}
$inputName=if ($Case -eq 'short') {'public-short.wav'} else {'long-ru-en.wav'}
$expectedHash=if ($Case -eq 'short') {
    '0da4284e1dcf61f1195fe4e5437a270e3e79cb44f1936a82125cfd34126547cd'
} else {
    '25914c5089af558362986b3e07838ebf5b62a94b3b33ac019bed8a9e8fc7c8ed'
}
$inputFile=Join-Path $root $inputName
$inputHash=(Get-FileHash -LiteralPath $inputFile).Hash.ToLower()
if ($inputHash -ne $expectedHash) {throw 'Unexpected fixture digest'}
$ffmpeg=Join-Path $root 'baseline\portable\ffmpeg.exe'
if ((Get-FileHash -LiteralPath $ffmpeg).Hash.ToLower() -ne 'ed8f66cb877087a96f5bbb40a2944f0e764f2ad8870d5cb647360d912e62bc07') {throw 'Unexpected FFmpeg binary'}
$env:RAYON_NUM_THREADS='2'
$env:OMP_NUM_THREADS='2'
$env:PATH="$(Split-Path -Parent $ffmpeg);$env:PATH"
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,OSArchitecture,TotalVisibleMemorySize |
  ConvertTo-Json | Out-File (Join-Path $out 'windows.json')
$processInfo=[Diagnostics.ProcessStartInfo]::new()
$processInfo.FileName=$binary
$processInfo.WorkingDirectory=Split-Path -Parent $binary
$processInfo.Arguments='"'+$inputFile+'" --model gigaam-multilingual-v2 --lang auto --no-gpu -f srt --output "'+(Join-Path $out "hosted-$Case.srt")+'"'
$processInfo.UseShellExecute=$false
$processInfo.RedirectStandardOutput=$true
$processInfo.RedirectStandardError=$true
$processInfo.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$processInfo.StandardErrorEncoding=[Text.UTF8Encoding]::new($false)
$clock=[Diagnostics.Stopwatch]::StartNew()
$proc=[Diagnostics.Process]::Start($processInfo)
$null=$proc.Handle
$stdout=$proc.StandardOutput.ReadToEndAsync()
$stderr=$proc.StandardError.ReadToEndAsync()
$minimum=[long]::MaxValue
$commit=[long]::MaxValue
$peak=0L
$guard=$null
$limit=if ($Case -eq 'short') {360} else {2400}
$minimumDisk=[long]::MaxValue
while (!$proc.WaitForExit(950)) {
    $proc.Refresh()
    try {$peak=[Math]::Max($peak,$proc.PeakWorkingSet64)} catch {}
    $memory=Get-CimInstance Win32_PerfRawData_PerfOS_Memory
    $minimum=[Math]::Min($minimum,[long]$memory.AvailableBytes)
    $commit=[Math]::Min($commit,[long]$memory.CommitLimit-[long]$memory.CommittedBytes)
    $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($root))
    $minimumDisk=[Math]::Min($minimumDisk,$drive.AvailableFreeSpace)
    if ($minimum -lt 690MB -or $commit -lt 900MB -or $minimumDisk -lt 4GB) {$guard='resource-floor'}
    if ($clock.Elapsed.TotalSeconds -gt $limit) {$guard='time'}
    if ($guard -and !$proc.HasExited) {taskkill.exe /PID $proc.Id /T /F | Out-Null; break}
}
$proc.WaitForExit()
$cpu=[ordered]@{total_cpu_seconds=$proc.TotalProcessorTime.TotalSeconds;user_cpu_seconds=$proc.UserProcessorTime.TotalSeconds;kernel_cpu_seconds=$proc.PrivilegedProcessorTime.TotalSeconds}
[IO.File]::WriteAllText((Join-Path $out "$Case.stdout.log"),$stdout.GetAwaiter().GetResult())
[IO.File]::WriteAllText((Join-Path $out "$Case.stderr.log"),$stderr.GetAwaiter().GetResult())
[ordered]@{binary_sha256=$hash;input_sha256=$inputHash;arguments=$processInfo.Arguments;exit=$proc.ExitCode;guard=$guard;
  wall_seconds=$clock.Elapsed.TotalSeconds;cpu=$cpu;peak_working_set=$peak;minimum_ram=$minimum;minimum_commit=$commit;minimum_disk=$minimumDisk} |
  ConvertTo-Json -Depth 5 | Out-File (Join-Path $out "native-$Case.json")
$known=@(Join-Path $env:LOCALAPPDATA 'com.autosubs'; Join-Path $env:APPDATA 'com.autosubs')|Select-Object -Unique
$trace=@(foreach ($directory in $known) {
    Get-ChildItem -LiteralPath $directory -Recurse -File -Filter 'autosubs.log*' -ErrorAction SilentlyContinue |
    Select-String -Pattern 'VAD:|CPUExecutionProvider|Session Options|intra.op|inter.op|ort::logging' |
    ForEach-Object {$_.Line}
})
$trace | Out-File (Join-Path $out "native-$Case-trace.txt")
if ($proc.ExitCode -ne 0) {exit $proc.ExitCode}
