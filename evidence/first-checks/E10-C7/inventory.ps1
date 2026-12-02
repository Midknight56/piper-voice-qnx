$ErrorActionPreference = 'Stop'
$revision = '670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05'
$hub = 'https://huggingface.co'
$repo = 'rhasspy/piper-voices'
$inventory = Invoke-RestMethod "$hub/api/models/$repo/revision/${revision}?blobs=true"
$files = $inventory.siblings | Where-Object {
    $_.rfilename -match '^en/en_(US|GB)/[^/]+/(medium|low)/[^/]+\.onnx$'
}

$free = @('alba', 'aru', 'cori', 'jenny_dioco', 'northern_english_male',
    'vctk', 'bryce', 'hifi_tts_92', 'joe', 'john', 'kristin', 'ljspeech',
    'mike', 'norman', 'sam')
$noncommercial = @('alan', 'semaine', 'hfc_female', 'hfc_male', 'l2arctic', 'ryan')

foreach ($file in $files) {
    $path = $file.rfilename
    $id = [IO.Path]::GetFileNameWithoutExtension($path)
    $name = $path.Split('/')[2]
    $folder = $path -replace '/[^/]+$', ''
    $card = (Invoke-WebRequest -UseBasicParsing "$hub/$repo/raw/$revision/$folder/MODEL_CARD").Content
    $license = [regex]::Match($card, '(?m)^\* (License: [^\r\n]+)').Groups[1].Value
    if (!$license -or !$file.size) { throw "Missing card licence or size for $id" }
    $dataset = [regex]::Matches($card, '(?m)^\* URL2?: (\S+)') | ForEach-Object {
        "<$($_.Groups[1].Value)>"
    }
    if ($name -eq 'bryce') { $dataset = 'Bryce Beattie recordings, about 750 samples' }
    if (!$dataset) { throw "Missing dataset for $id" }
    $class = 'UNCLEAR'
    if ($name -in $free -or $id -eq 'en_US-kathleen-medium') { $class = 'FREE FOR ANY USE' }
    if ($name -in $noncommercial) { $class = 'NOT FOR COMMERCIAL USE' }
    if ($name -eq 'lessac') { $class = 'RESEARCH ONLY' }
    '| {0} | `{1}` | {2} | [Card]({3}) | {4} | {5} |' -f $id, $license,
        ($dataset -join ', '), "$hub/$repo/blob/$revision/$folder/MODEL_CARD",
        $file.size, $class
}
