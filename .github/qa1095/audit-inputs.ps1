$ErrorActionPreference='Stop'
$ffmpeg=(Resolve-Path 'baseline/portable/ffmpeg.exe').Path
$normalized=Join-Path (Get-Location) 'normalized-audit.wav'
& $ffmpeg -nostdin -hide_banner -loglevel error -vn -sn -dn -i long-ru-en.wav -ar 16000 -ac 1 -c:a pcm_s16le -map_metadata -1 -f wav -nostats -y $normalized
if ($LASTEXITCODE -ne 0) {exit $LASTEXITCODE}
$pcmLine=& $ffmpeg -v error -i $normalized -map 0:a:0 -c:a copy -f hash -hash sha256 -
if ($LASTEXITCODE -ne 0) {exit $LASTEXITCODE}
$pcm=$pcmLine.Split('=',2)[1].Trim()
if ($pcm -ne '594381d51b534acc9189879e4365434f9f5effb342a7e29f466c38756b335141') {throw 'Unexpected PCM payload'}
$expected=@{
    'multilingual_v2_rnnt_encoder.int8.onnx'='0c460231ed0d57e2f6251601d5459dd05cf55ab6a50b55ae2de9333f5bf58d3d'
    'multilingual_v2_rnnt_advance.onnx'='7cba5f1245f9c14d2b9ec70c33d49b83babd864bb6753e8b6031dd4d7f1e80cc'
    'multilingual_v2_rnnt_e2e_tokenizer.model'='3b049685e51a893350452f31613b47f4bd7640857f53facdf32266de82df3c0a'
    'ggml-silero-v5.1.2.bin'='29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf'
}
$models=Join-Path $env:LOCALAPPDATA 'com.autosubs'
$assets=@(Get-ChildItem -LiteralPath $models -Recurse -File | Where-Object {$expected.ContainsKey($_.Name)})
$modelReceipts=@(foreach ($asset in $assets) {
    $digest=(Get-FileHash -LiteralPath $asset.FullName).Hash.ToLower()
    [ordered]@{file=$asset.Name;sha256=$digest;bytes=$asset.Length;matches=$digest -eq $expected[$asset.Name]}
})
$allMatch=@($modelReceipts | Where-Object {!$_.matches}).Count -eq 0 -and @($modelReceipts.file | Select-Object -Unique).Count -eq $expected.Count
[ordered]@{pcm_sha256=$pcm;ffmpeg_sha256=(Get-FileHash -LiteralPath $ffmpeg).Hash.ToLower();samples=31272160;
  seconds=1954.51;model_revision='2ba2f3882940b11703320abcbf3163b0247a57ef';model_assets=$modelReceipts;model_verified=$allMatch} |
  ConvertTo-Json -Depth 6 | Out-File 'evidence/input-audit.json'
