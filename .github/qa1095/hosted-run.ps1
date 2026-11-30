param(
    [ValidateSet('short','long')][string]$Case,
    [ValidateSet('baseline','candidate')][string]$Revision
)
$ErrorActionPreference='Stop'
$root=(Get-Location).Path
$out=Join-Path $root 'evidence'
$raw=Join-Path $root 'raw'
New-Item -ItemType Directory -Force -Path $out,$raw | Out-Null
$label="$Revision-$Case"
$sourceSha=if ($Revision -eq 'baseline') {'5bac62c731780989c4ebc4e138fa0515716a2a9d'} else {'359d7d33167e593b1121e73ae7e1297858c48d29'}
$expectedBinary=if ($Revision -eq 'baseline') {
    '5e384d93788608d60852310b4fdc8319034cdf3791eb6d01817b81cc0c46bad7'
} else {
    '041a360456c2dba256851b93bd6b971486492341598f4b5ca66b524b8800b26a'
}
$binary=Join-Path $root 'baseline\portable\autosubs.exe'
$hash=(Get-FileHash -LiteralPath $binary).Hash.ToLower()
if ($hash -ne $expectedBinary) {throw 'Unexpected native executable digest'}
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
$env:RUST_LOG='info'
$env:RAYON_NUM_THREADS='2'
$env:OMP_NUM_THREADS='2'
$env:PATH="$(Split-Path -Parent $ffmpeg);$env:PATH"
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,OSArchitecture,TotalVisibleMemorySize |
  ConvertTo-Json | Out-File (Join-Path $out 'windows.json')
Get-CimInstance Win32_Processor | Select-Object Name,NumberOfCores,NumberOfLogicalProcessors |
  ConvertTo-Json | Out-File (Join-Path $out 'cpu.json')
$processInfo=[Diagnostics.ProcessStartInfo]::new()
$processInfo.FileName=$binary
$processInfo.WorkingDirectory=Split-Path -Parent $binary
$processInfo.Arguments='"'+$inputFile+'" --model gigaam-multilingual-v2 --lang auto --no-gpu -f srt --output "'+(Join-Path $raw "$label.srt")+'"'
$processInfo.UseShellExecute=$false
$processInfo.RedirectStandardOutput=$true
$processInfo.RedirectStandardError=$true
$processInfo.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$processInfo.StandardErrorEncoding=[Text.UTF8Encoding]::new($false)
$started=[DateTimeOffset]::UtcNow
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
$wall=$clock.Elapsed.TotalSeconds
[IO.File]::WriteAllText((Join-Path $raw "$label.stdout.log"),$stdout.GetAwaiter().GetResult())
[IO.File]::WriteAllText((Join-Path $raw "$label.stderr.log"),$stderr.GetAwaiter().GetResult())
$known=@(Join-Path $env:LOCALAPPDATA 'com.autosubs'; Join-Path $env:APPDATA 'com.autosubs')|Select-Object -Unique
$trace=@(foreach ($directory in $known) {
    Get-ChildItem -LiteralPath $directory -Recurse -File -Filter 'autosubs.log*' -ErrorAction SilentlyContinue |
    Select-String -Pattern 'VAD:|CPUExecutionProvider|Session Options|intra.op|inter.op|ort::logging' |
    ForEach-Object {$_.Line}
})
$trace=@($trace | Where-Object {
    $stamp=$_.Split(' ',2)[0]
    [DateTimeOffset]::Parse($stamp) -ge $started
})
$trace | Out-File (Join-Path $raw "$label-trace.txt")
$vad=@(foreach ($line in $trace) {
    if ($line -match 'VAD: detected (\d+) speech segment\(s\) in ([0-9.]+)s') {
        [ordered]@{segments=[int]$Matches[1];seconds=[double]$Matches[2]}
    }
})
$providerLines=@($trace | Where-Object {$_ -match 'CPUExecutionProvider'})
$configLines=@($trace | Where-Object {$_ -match 'Session Options|intra.op|inter.op'})
$intra=if ($Revision -eq 'baseline') {'auto'} else {'3'}
[ordered]@{source=$sourceSha;binary_sha256=$hash;input_sha256=$inputHash;exit=$proc.ExitCode;guard=$guard;
  model='gigaam-multilingual-v2';lang='auto';gpu=$false;format='srt';rust_log=$env:RUST_LOG;
  wall_seconds=$wall;cpu=$cpu;peak_working_set=$peak;minimum_ram=$minimum;minimum_commit=$commit;minimum_disk=$minimumDisk;
  trace=@{vad=$vad;cpu_provider_log_lines=$providerLines.Count;session_option_log_lines=$configLines.Count};
  source_sessions=@{ep='CPU';intra_op=$intra;inter_op='auto';ort='1.24.2'}} |
  ConvertTo-Json -Depth 7 | Out-File (Join-Path $out "$label.json")
if ($proc.ExitCode -ne 0) {exit $proc.ExitCode}
