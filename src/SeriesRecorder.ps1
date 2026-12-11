#requires -version 2.0
# TS series complete checker - recording library browser for Windows 7 / Windows PowerShell 2.0+
# ================ 
# 公開用ビルド 1.0「TSシリーズ完結チェッカー」: 既定フォルダーは空欄です（自宅サーバーのパスは含みません）。

param([string]$Mode = '', [string]$RequestPath = '', [string]$ResultPath = '', [string]$ProgressPath = '')
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
if ([string]::IsNullOrEmpty($env:SERIES_EIT_READER_SOURCE) -or -not (Test-Path -LiteralPath $env:SERIES_EIT_READER_SOURCE)) { throw 'TS内番組情報の読み取りモジュールが見つかりません。' }
Add-Type -Path $env:SERIES_EIT_READER_SOURCE -ErrorAction Stop
$script:scanScriptPath = $MyInvocation.MyCommand.Path

function Convert-Width($text) {
    if ($null -eq $text) { return '' }
    $value = ([string]$text).Replace([char]0xFF03, '#').Replace([char]0x266F, '#').Replace([char]0x3000, ' ')
    for ($digit = 0; $digit -le 9; $digit++) { $value = $value.Replace([char](0xFF10 + $digit), [char](0x30 + $digit)) }
    return $value.Normalize([System.Text.NormalizationForm]::FormKC)
}

function Normalize-SeriesName($text) {
    $value = Convert-Width $text
    $flagWords = '(?:放送開始[^\]]*|[^\]]*周年[^\]]*|新番組|最終回|最終話|特別編|特番|新|終|再|字|デ|二|初|生|解説|無料|字幕)' 
    $flagPatterns = @(
        '^\s*\[\s*' + $flagWords + '\s*\]\s*',
        '^\s*【\s*' + $flagWords + '\s*】\s*',
        '^\s*\(\s*' + $flagWords + '\s*\)\s*',
        '^\s*（\s*' + $flagWords + '\s*）\s*',
        '^\s*(?:終|新)\s*[:：]\s*'
    )
    $suffixFlagPatterns = @(
        '\s*\[\s*(?:最終回|最終話|終|再|字|デ|二|初|生)\s*\]\s*$',
        '\s*【\s*(?:最終回|最終話|終|再|字|デ|二|初|生)\s*】\s*$',
        '\s*\(\s*(?:最終回|最終話|終|再|字|デ|二|初|生)\s*\)\s*$',
        '\s*（\s*(?:最終回|最終話|終|再|字|デ|二|初|生)\s*）\s*$'
    )
    for ($pass = 0; $pass -lt 4; $pass++) {
        foreach ($pattern in $flagPatterns) { $value = [System.Text.RegularExpressions.Regex]::Replace($value, $pattern, '', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) }
        foreach ($pattern in $suffixFlagPatterns) { $value = [System.Text.RegularExpressions.Regex]::Replace($value, $pattern, '', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) }
    }
    $seasonPatterns = @(
        '\s*\(?\s*(?:第\s*)?(?:\d+|[一二三四五六七八九十]+)\s*(?:期|クール|シーズン)\s*(?:\([^\)]*\)|（[^）]*）)?\s*$',
        '\s*\(?\s*(?:Season\s*\d+|S\s*\d+|\d+(?:st|nd|rd|th)\s+Season)\s*(?:\([^\)]*\)|（[^）]*）)?\s*$'
    )
    for ($pass = 0; $pass -lt 3; $pass++) {
        foreach ($pattern in $seasonPatterns) { $value = [System.Text.RegularExpressions.Regex]::Replace($value, $pattern, '', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) }
    }
    # 話数抽出に失敗したタイトルも、シリーズ名の末尾に残った #11 / 第11話 を作品キーから取り除く。
    $value = [System.Text.RegularExpressions.Regex]::Replace($value, '\s*(?:#|第)\s*\d+\s*(?:話)?\s*$', '')
    # 番組枠名がタイトル末尾に付く録画名は枠名をシリーズ名から外す。
    $value = [System.Text.RegularExpressions.Regex]::Replace($value, '\s+FRIDAY\s+ANIME\s+NIGHT\s*$', '', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    # 日5などの放送枠名の後に作品名が引用される場合は、引用符内を作品名として使う。
    if ($value -match '^\s*(?:日5|ノイタミナ|アニメイズム|スーパーアニメイズム|アニメA|アニメB)\s*[「『](.+?)[」』]') { $value = $matches[1] }
    # EDCBの録画名には「[新]TVアニメ「作品名」第1話」のような形式がある。
    # ジャンル接頭語ではなく、最初の引用符内を作品名として扱う。
    if ($value -match '^\s*(?:(?i:TV)\s*)?(?:テレビ)?アニメ(?:ーション)?\s*[「『](.+?)[」』]') { $value = $matches[1] }
    $value = [System.Text.RegularExpressions.Regex]::Replace($value, '\s+', ' ').Trim(' ', '　', '「', '」', '『', '』', '：', ':', '－', '-', '(', ')', '（', '）', '[', ']')
    return $value
}

function Get-SeriesAliasKey($text) {
    $value = Normalize-SeriesName $text
    $value = $value.ToLowerInvariant()
    return [System.Text.RegularExpressions.Regex]::Replace($value, '[\s\p{P}\p{S}]', '')
}

function Build-SeriesAliasDictionary($items) {
    $variantCounts = @{}
    foreach ($item in $items) {
        $key = Get-SeriesAliasKey $item.Series
        if ([string]::IsNullOrEmpty($key)) { continue }
        if (-not $variantCounts.ContainsKey($key)) { $variantCounts[$key] = @{} }
        $name = Normalize-SeriesName $item.Series
        if (-not $variantCounts[$key].ContainsKey($name)) { $variantCounts[$key][$name] = 0 }
        $variantCounts[$key][$name]++
    }
    $aliases = @{}
    $canonicalNames = @{}
    foreach ($key in $variantCounts.Keys) {
        $bestName = $null; $bestCount = -1
        foreach ($name in $variantCounts[$key].Keys) {
            $count = $variantCounts[$key][$name]
            if ($count -gt $bestCount -or ($count -eq $bestCount -and ($null -eq $bestName -or $name.Length -lt $bestName.Length))) { $bestName = $name; $bestCount = $count }
        }
        $aliases[$key] = $bestName
        $canonicalNames[$key] = $bestName
    }
    $keys = @($canonicalNames.Keys | Sort-Object { $_.Length })
    foreach ($key in $keys) {
        foreach ($shortKey in $keys) {
            if ($shortKey.Length -lt 6 -or $shortKey.Length -ge $key.Length) { continue }
            if ($key.StartsWith($shortKey, [StringComparison]::Ordinal)) {
                $tail = $key.Substring($shortKey.Length)
                if ($tail -match '^(?:第?(?:\d+|[一二三四五六七八九十]+)(?:期|クール|シーズン)|season\d+|s\d+|\d+(?:st|nd|rd|th)season|\([^)]*\)|（[^）]*）)+$') {
                    $aliases[$key] = $canonicalNames[$shortKey]
                    break
                }
            }
        }
    }
    foreach ($item in $items) {
        $key = Get-SeriesAliasKey $item.Series
        if ($aliases.ContainsKey($key)) { $item.Series = $aliases[$key] }
    }
    $referenceTitles = @{}
    foreach ($item in $items) {
        if ($item.HasSidecar -or $item.MetadataSource -eq 'TS内EIT') {
            $seriesKey = Get-SeriesAliasKey $item.Series
            if ($aliases.ContainsKey($seriesKey)) { $referenceName = $aliases[$seriesKey] } else { $referenceName = $item.Series }
            $referenceKey = Get-SeriesAliasKey $referenceName
            if ($referenceKey.Length -ge 4) { $referenceTitles[$referenceKey] = $referenceName }
        }
    }
    foreach ($item in $items) {
        if ($item.HasSidecar -or $item.MetadataSource -eq 'TS内EIT') { continue }
        $programKey = Get-SeriesAliasKey $item.Program
        $bestKey = $null; $bestName = $null; $ambiguous = $false
        foreach ($referenceKey in $referenceTitles.Keys) {
            $isDirectlyQuoted = $false
            if ($referenceKey.Length -ge 4) {
                $referenceName = $referenceTitles[$referenceKey]
                $isDirectlyQuoted = ($item.Program.Contains(('「' + $referenceName + '」')) -or $item.Program.Contains(('『' + $referenceName + '』')) -or $item.Program.Contains(('【' + $referenceName + '】')) -or $item.Program.Contains(('[' + $referenceName + ']')))
            }
            if (($referenceKey.Length -ge 6 -and $programKey.Contains($referenceKey)) -or $isDirectlyQuoted) {
                if ($null -eq $bestKey -or $referenceKey.Length -gt $bestKey.Length) {
                    $bestKey = $referenceKey; $bestName = $referenceTitles[$referenceKey]; $ambiguous = $false
                }
                elseif ($referenceKey.Length -eq $bestKey.Length -and $referenceTitles[$referenceKey] -ne $bestName) { $ambiguous = $true }
            }
        }
        if ($null -ne $bestName -and -not $ambiguous) { $item.Series = $bestName }
    }
    return $aliases
}

function Get-RecordInfo($sidecar, $inRange, $hasTs) {
    $enc = [System.Text.Encoding]::GetEncoding(932)
    $lines = [System.IO.File]::ReadAllLines($sidecar.FullName, $enc)
    $dateLine = $null
    $dateIndex = -1
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($lines[$i] -match '^\s*\d{4}/\d{1,2}/\d{1,2}') { $dateLine = $lines[$i]; $dateIndex = $i; break }
    }
    if ($dateIndex -lt 0 -or $dateIndex + 2 -ge $lines.Length) { return $null }
    $channel = $lines[$dateIndex + 1].Trim()
    $program = $lines[$dateIndex + 2].Trim()
    $isFinal = ($program -match '(\[終\]|【終】|\(終\)|（終）|最終回|最終話|完結)')
    $episode = $null
    $normalized = Convert-Width $program
    $series = $normalized
    if ($normalized -match '(?:#|第)\s*(\d+)\s*(?:話)?') {
        $episode = [int]$matches[1]
        $markerPosition = $normalized.IndexOf([string]$matches[0], [StringComparison]::Ordinal)
        if ($markerPosition -ge 0) { $series = $normalized.Substring(0, $markerPosition) }
        if ($markerPosition -le 0) {
            $fileTitle = Convert-Width ($sidecar.Name -replace '\.ts\.program\.txt$', '')
            $fileTitle = [System.Text.RegularExpressions.Regex]::Replace($fileTitle, '\s*\d{4}年\d{1,2}月\d{1,2}日.*$', '')
            if ($fileTitle -match '(?:#|第)\s*\d+\s*(?:話)?') { $fileTitle = $fileTitle.Substring(0, $fileTitle.IndexOf([string]$matches[0], [StringComparison]::Ordinal)) }
            $series = $fileTitle
        }
    }
    elseif ($normalized -match '(?:^|\s)(\d{1,3})\s*(?:話|回)\s*') {
        $episode = [int]$matches[1]
        $markerPosition = $normalized.IndexOf([string]$matches[0], [StringComparison]::Ordinal)
        if ($markerPosition -gt 0) { $series = $normalized.Substring(0, $markerPosition) }
    }
    elseif ($normalized -match '\s(\d{1,3})\.\s+') {
        $episode = [int]$matches[1]
        $markerPosition = $normalized.IndexOf([string]$matches[0], [StringComparison]::Ordinal)
        if ($markerPosition -ge 0) { $series = $normalized.Substring(0, $markerPosition) }
    }
    else {
        $series = $series -replace '(\[終\]|【終】|\(終\)|（終）|最終回|最終話|完結)\s*$', ''
        $series = $series -replace '(?:「|『).*$',''
        $series = $series -replace '\s*\[(?:新|再|終|字|デ|二|初)\]\s*$', ''
        $series = $series -replace '\s*[（(](?:新|再|終|字|デ|二|初)[）)]\s*$', ''
    }
    # .program.txtの番組名に表記差があっても、録画ファイル名の作品名・話数を優先して同一規則で揃える。
    $filenameParts = Get-RecordingFilenameParts $sidecar
    $filenameParsed = Get-SeriesEpisodeFromTitle $filenameParts.Title
    if ($null -ne $filenameParsed.Episode -and ($null -eq $episode -or $episode -eq $filenameParsed.Episode)) {
        if (-not [string]::IsNullOrEmpty([string]$filenameParsed.Series)) { $series = $filenameParsed.Series }
        if ($null -eq $episode) { $episode = $filenameParsed.Episode }
    }
    $series = Normalize-SeriesName $series
    # 「作品名『副題』」は副題を除くが、「『ヤニねこ』」のような作品名全体の引用符は残す。
    if ($series -match '^(.+?)(?:「|『)') { $series = Normalize-SeriesName $matches[1] }
    if ([string]::IsNullOrEmpty($series)) { $series = Normalize-SeriesName $program }
    $tsPath = $sidecar.FullName -replace '\.program\.txt$', ''
    $date = $dateLine.Trim()
    if ($null -eq $hasTs) { $hasTs = (Test-Path -LiteralPath $tsPath) }
    $record = New-Object PSObject -Property @{ Series=$series; Episode=$episode; Program=$program; Channel=$channel; Date=$date; IsFinal=$isFinal; InRange=$inRange; Sidecar=$sidecar.FullName; HasSidecar=$true; MetadataSource='番組情報'; TsPath=$tsPath; HasTs=[bool]$hasTs; EitDescription=''; EitStartTime=$null }
    return $record
}

function Convert-JapaneseEpisodeNumber($numberText) {
    if ($numberText -match '^\d+$') { return [int]$numberText }
    $digits = @{ '〇'=0; '零'=0; '一'=1; '二'=2; '三'=3; '四'=4; '五'=5; '六'=6; '七'=7; '八'=8; '九'=9 }
    if ($numberText.Contains('十')) {
        $parts = $numberText.Split('十')
        $tens = 1; $ones = 0
        if ($parts[0].Length -gt 0 -and $digits.ContainsKey($parts[0])) { $tens = $digits[$parts[0]] }
        if ($parts.Length -gt 1 -and $parts[1].Length -gt 0 -and $digits.ContainsKey($parts[1])) { $ones = $digits[$parts[1]] }
        return ($tens * 10 + $ones)
    }
    if ($digits.ContainsKey($numberText)) { return $digits[$numberText] }
    return $null
}

function Get-SeriesEpisodeFromTitle($program) {
    $normalized = Convert-Width $program
    $parseTitle = $normalized
    $flagTokens = '(?:新番組|最終回|最終話|特別編|特番|新|終|再|字|デ|二|初|生|解説|無料|字幕)'
    $flagPattern = '^\s*(?:\[\s*' + $flagTokens + '\s*\]|【\s*' + $flagTokens + '\s*】|\(\s*' + $flagTokens + '\s*\)|（\s*' + $flagTokens + '\s*）)\s*'
    for ($pass = 0; $pass -lt 4; $pass++) {
        $withoutFlag = [System.Text.RegularExpressions.Regex]::Replace($parseTitle, $flagPattern, '')
        if ($withoutFlag -eq $parseTitle) { break }
        $parseTitle = $withoutFlag
    }
    $episode = $null; $series = $parseTitle
    $leading = [System.Text.RegularExpressions.Regex]::Match($parseTitle, '^\s*(?:#\s*(\d+)|第\s*([0-9〇零一二三四五六七八九十]+)\s*(?:話|回))\s*')
    if ($leading.Success) {
        if ($leading.Groups[1].Success) { $episode = [int]$leading.Groups[1].Value }
        else { $episode = Convert-JapaneseEpisodeNumber ([string]$leading.Groups[2].Value) }
        $series = $parseTitle.Substring($leading.Length)
        # タイトル内に #1 などがもう一度含まれる録画名では、その位置より前を作品名にする。
        if ($series -match '(?:#\s*(\d+)|第\s*([0-9〇零一二三四五六七八九十]+)\s*(?:話|回))') {
            $marker = [string]$matches[0]
            $position = $series.IndexOf($marker, [StringComparison]::Ordinal)
            if ($position -gt 0) { $series = $series.Substring(0, $position) }
        }
    }
    elseif ($parseTitle -match '#\s*(\d+)') {
        $episode = [int]$matches[1]
        $marker = [string]$matches[0]
        $position = $parseTitle.IndexOf($marker, [StringComparison]::Ordinal)
        if ($position -gt 0) { $series = $parseTitle.Substring(0, $position) }
    }
    elseif ($parseTitle -match '第\s*([0-9〇零一二三四五六七八九十]+)\s*(?:話|回)') {
        $episode = Convert-JapaneseEpisodeNumber ([string]$matches[1])
        $marker = [string]$matches[0]
        $position = $parseTitle.IndexOf($marker, [StringComparison]::Ordinal)
        if ($position -gt 0) { $series = $parseTitle.Substring(0, $position) }
    }
    elseif ($parseTitle -match '\s(\d{1,3})\.\s+') {
        $episode = [int]$matches[1]
        $position = $parseTitle.IndexOf([string]$matches[0], [StringComparison]::Ordinal)
        if ($position -gt 0) { $series = $parseTitle.Substring(0, $position) }
    }
    $series = Normalize-SeriesName $series
    if ($series -match '^(.+?)(?:「|『)') { $series = Normalize-SeriesName $matches[1] }
    return @{ Series=$series; Episode=$episode; Program=$normalized; IsFinal=($normalized -match '(\[終\]|【終】|\(終\)|（終）|最終回|最終話|完結)') }
}

function Convert-RecordingDateTime($dateText) {
    if ($dateText -match '(\d{4})/(\d{1,2})/(\d{1,2}).*?(\d{1,2}):(\d{2})') {
        try { $base = New-Object DateTime -ArgumentList @([int]$matches[1], [int]$matches[2], [int]$matches[3]); return $base.AddHours([int]$matches[4]).AddMinutes([int]$matches[5]) } catch { }
    }
    return $null
}

function Initialize-EitCache {
    $script:eitCache = @{}
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) { $cacheFolder = Join-Path $env:LOCALAPPDATA 'EDCBSeriesBrowser' }
    else { $cacheFolder = Join-Path $env:APPDATA 'EDCBSeriesBrowser' }
    if (-not (Test-Path -LiteralPath $cacheFolder)) { [void][System.IO.Directory]::CreateDirectory($cacheFolder) }
    $script:eitCachePath = Join-Path $cacheFolder 'eit-cache.xml'
    if (Test-Path -LiteralPath $script:eitCachePath) {
        try {
            $xml = [System.IO.File]::ReadAllText($script:eitCachePath, [System.Text.Encoding]::Unicode)
            $loaded = [System.Management.Automation.PSSerializer]::Deserialize($xml)
            if ($loaded -is [System.Collections.IDictionary]) { $script:eitCache = $loaded }
        } catch { $script:eitCache = @{} }
    }
}

function Get-TsEit($tsPath, $targetTime) {
    try {
        $file = Get-Item -LiteralPath $tsPath -ErrorAction Stop
        $key = $file.FullName.ToLowerInvariant()
        if ($script:eitCache.ContainsKey($key)) {
            $cached = $script:eitCache[$key]
            if ([long]$cached.Length -eq [long]$file.Length -and [long]$cached.Ticks -eq [long]$file.LastWriteTimeUtc.Ticks) { return $cached.Info }
        }
        $hasTarget = ($null -ne $targetTime)
        if (-not $hasTarget) { $targetTime = [DateTime]::MinValue }
        $info = [TsEitReader]::Read($file.FullName, [DateTime]$targetTime, [bool]$hasTarget)
        $script:eitCache[$key] = New-Object PSObject -Property @{ Length=[long]$file.Length; Ticks=[long]$file.LastWriteTimeUtc.Ticks; Info=$info }
        return $info
    } catch { return $null }
}

function Save-EitCache {
    if ([string]::IsNullOrEmpty($script:eitCachePath)) { return }
    try {
        $xml = [System.Management.Automation.PSSerializer]::Serialize($script:eitCache, 5)
        $tempPath = $script:eitCachePath + '.tmp'
        [System.IO.File]::WriteAllText($tempPath, $xml, [System.Text.Encoding]::Unicode)
        if (Test-Path -LiteralPath $script:eitCachePath) { Remove-Item -LiteralPath $script:eitCachePath -Force }
        [System.IO.File]::Move($tempPath, $script:eitCachePath)
    } catch { }
}

function Apply-TsEit($record, $targetTime) {
    if ($null -eq $record -or -not $record.HasTs) { return $record }
    $eit = Get-TsEit $record.TsPath $targetTime
    if ($null -eq $eit -or [string]::IsNullOrEmpty(([string]$eit.Title).Trim())) { return $record }
    $parsed = Get-SeriesEpisodeFromTitle ([string]$eit.Title)
    if (-not [string]::IsNullOrEmpty(([string]$parsed.Series).Trim())) {
        $record.Series = $parsed.Series
        if ($null -ne $parsed.Episode) { $record.Episode = $parsed.Episode }
    }
    $record.Program = [string]$eit.Title
    $record.IsFinal = ([bool]$record.IsFinal -or [bool]$parsed.IsFinal)
    $record.MetadataSource = 'TS内EIT'
    $record.EitDescription = [string]$eit.Description
    if ($eit.HasStart) { $record.EitStartTime = $eit.StartLocal }
    return $record
}

function Get-RecordingFilenameParts($file) {
    $name = [string]$file.Name
    if ($name.EndsWith('.ts.program.txt', [StringComparison]::OrdinalIgnoreCase)) {
        $stem = $name.Substring(0, $name.Length - '.ts.program.txt'.Length)
    }
    else { $stem = [System.IO.Path]::GetFileNameWithoutExtension($name) }
    $stem = Convert-Width $stem
    $dateText = ''
    if ($stem -match '^(\d{12})\s*') {
        $stamp = [string]$matches[1]
        $dateText = $stamp.Substring(0,4) + '/' + $stamp.Substring(4,2) + '/' + $stamp.Substring(6,2) + ' ' + $stamp.Substring(8,2) + ':' + $stamp.Substring(10,2)
        $stem = $stem.Substring($matches[0].Length)
    }
    elseif ($stem -match '^(\d{4})年\s*(\d{1,2})月\s*(\d{1,2})日\s*(\d{1,2})時\s*(\d{1,2})分\s*') {
        $dateText = ('{0}/{1:D2}/{2:D2} {3:D2}:{4:D2}' -f [int]$matches[1], [int]$matches[2], [int]$matches[3], [int]$matches[4], [int]$matches[5])
        $stem = $stem.Substring($matches[0].Length)
    }
    $title = [System.Text.RegularExpressions.Regex]::Replace($stem, '\s+\d{4}年\d{1,2}月\d{1,2}日.*$', '').Trim()
    return @{ Title=$title; Date=$dateText; TargetTime=(Convert-RecordingDateTime $dateText) }
}

function Get-RecordInfoFromTsFilename($file, $inRange) {
    $parts = Get-RecordingFilenameParts $file
    $title = [string]$parts.Title
    $parsed = Get-SeriesEpisodeFromTitle $title
    $record = New-Object PSObject -Property @{ Series=$parsed.Series; Episode=$parsed.Episode; Program=$title; Channel=''; Date=$parts.Date; IsFinal=$parsed.IsFinal; InRange=$inRange; Sidecar=''; HasSidecar=$false; MetadataSource='ファイル名'; TsPath=$file.FullName; HasTs=$true; EitDescription=''; EitStartTime=$null }
    return Apply-TsEit $record $parts.TargetTime
}

function Scan-Library($rootPath, $rangeStart, $rangeEndExclusive, $progressPath) {
    Initialize-EitCache
    $items = New-Object System.Collections.ArrayList
    $inventory = New-Object System.Collections.ArrayList
    $errors = 0
    $eligible = 0
    $missingSidecar = 0
    $eitCount = 0
    $finalCandidateCount = 0
    $checked = 0
    $cancelled = $false
    $pending = New-Object System.Collections.Stack
    $pending.Push($rootPath)

    # まず名前とファイル情報だけを集め、番組情報の中身はまだ読み込まない。
    while ($pending.Count -gt 0) {
        $folder = [string]$pending.Pop()
        try { $entries = Get-ChildItem -LiteralPath $folder -ErrorAction Stop }
        catch { $errors++; continue }
        $sidecarSet = @{}
        foreach ($candidate in $entries) {
            if (-not $candidate.PSIsContainer -and $candidate.Name.EndsWith('.ts.program.txt', [StringComparison]::OrdinalIgnoreCase)) {
                $tsKey = ($candidate.FullName -replace '\.program\.txt$', '').ToLowerInvariant()
                $sidecarSet[$tsKey] = $true
            }
        }
        foreach ($entry in $entries) {
            $checked++
            if ($entry.PSIsContainer) {
                if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { $pending.Push($entry.FullName) }
            }
            elseif ($entry.Name.EndsWith('.ts.program.txt', [StringComparison]::OrdinalIgnoreCase)) {
                $tsKey = ($entry.FullName -replace '\.program\.txt$', '').ToLowerInvariant()
                [void]$inventory.Add((New-Object PSObject -Property @{ File=$entry; HasSidecar=$true; HasTs=[bool]$sidecarSet.ContainsKey($tsKey) }))
            }
            elseif ($entry.Name.EndsWith('.ts', [StringComparison]::OrdinalIgnoreCase)) {
                $sidecarKey = $entry.FullName.ToLowerInvariant()
                if (-not $sidecarSet.ContainsKey($sidecarKey)) {
                    [void]$inventory.Add((New-Object PSObject -Property @{ File=$entry; HasSidecar=$false; HasTs=$true }))
                }
            }
            if (-not [string]::IsNullOrEmpty($progressPath) -and ($checked % 500) -eq 0) {
                try { [System.IO.File]::WriteAllText($progressPath, ('ファイル一覧を確認中… {0} エントリ' -f $checked), [System.Text.Encoding]::Unicode) } catch { }
            }
        }
    }

    # 指定期間内の番組情報だけを読み、最終回録画済み候補を探す。
    $processed = 0
    foreach ($candidate in $inventory) {
        $entry = $candidate.File
        $inRange = (($null -eq $rangeStart -or $entry.LastWriteTime -ge $rangeStart) -and ($null -eq $rangeEndExclusive -or $entry.LastWriteTime -lt $rangeEndExclusive))
        if (-not $inRange) { continue }
        $eligible++
        if (-not $candidate.HasSidecar) { $missingSidecar++ }
        try {
            if ($candidate.HasSidecar) {
                $tsKey = ($entry.FullName -replace '\.program\.txt$', '').ToLowerInvariant()
                $r = Get-RecordInfo $entry $true ([bool]$candidate.HasTs)
                if ($null -eq $r -and $candidate.HasTs) {
                    $tsPath = $entry.FullName -replace '\.program\.txt$', ''
                    $r = Get-RecordInfoFromTsFilename (Get-Item -LiteralPath $tsPath) $true
                }
            }
            else { $r = Get-RecordInfoFromTsFilename $entry $true }
            if ($null -ne $r) {
                if ($r.MetadataSource -eq 'TS内EIT') { $eitCount++ }
                if ($r.IsFinal -and $r.HasTs) { $finalCandidateCount++ }
                [void]$items.Add($r)
            }
        }
        catch { $errors++ }
        $processed++
        if (-not [string]::IsNullOrEmpty($progressPath) -and ($processed % 50) -eq 0) {
            try { [System.IO.File]::WriteAllText($progressPath, ('期間内の録画情報を確認中… {0}/{1} 件 / 最終回候補 {2} 件' -f $processed, $eligible, $finalCandidateCount), [System.Text.Encoding]::Unicode) } catch { }
        }
    }

    # 期間内で見つかった最終回候補のシリーズだけ、他期間のファイル名を照合する。
    # 一致した録画だけ番組情報を追加で読み、各話ツリーに含める。
    $candidateSeries = @{}
    foreach ($item in $items) {
        if ($item.InRange -and $item.IsFinal -and $item.HasTs) {
            $key = Get-SeriesAliasKey $item.Series
            if (-not [string]::IsNullOrEmpty($key)) { $candidateSeries[$key] = $item.Series }
        }
    }
    if ($candidateSeries.Count -gt 0) {
        $matchedCount = 0
        foreach ($candidate in $inventory) {
            $entry = $candidate.File
            $inRange = (($null -eq $rangeStart -or $entry.LastWriteTime -ge $rangeStart) -and ($null -eq $rangeEndExclusive -or $entry.LastWriteTime -lt $rangeEndExclusive))
            if ($inRange) { continue }
            $parts = Get-RecordingFilenameParts $entry
            $filenameSeries = Get-SeriesEpisodeFromTitle $parts.Title
            $key = Get-SeriesAliasKey $filenameSeries.Series
            if (-not $candidateSeries.ContainsKey($key)) { continue }
            try {
                if ($candidate.HasSidecar) {
                    $r = Get-RecordInfo $entry $false ([bool]$candidate.HasTs)
                    if ($null -eq $r -and $candidate.HasTs) {
                        $tsPath = $entry.FullName -replace '\.program\.txt$', ''
                        $r = Get-RecordInfoFromTsFilename (Get-Item -LiteralPath $tsPath) $false
                    }
                }
                else { $r = Get-RecordInfoFromTsFilename $entry $false }
                if ($null -ne $r) { if ($r.MetadataSource -eq 'TS内EIT') { $eitCount++ }; [void]$items.Add($r) }
            }
            catch { $errors++ }
            $matchedCount++
            if (-not [string]::IsNullOrEmpty($progressPath) -and ($matchedCount % 25) -eq 0) {
                try { [System.IO.File]::WriteAllText($progressPath, ('完了候補シリーズの各話を確認中… {0} 件 / TS内EIT {1} 件' -f $matchedCount, $eitCount), [System.Text.Encoding]::Unicode) } catch { }
            }
        }
    }
    $aliases = Build-SeriesAliasDictionary $items
    Save-EitCache
    return @{ Items=$items; Errors=$errors; Eligible=$eligible; MissingSidecar=$missingSidecar; EitCount=$eitCount; CompletedCandidates=$candidateSeries.Count; Checked=$checked; AliasCount=$aliases.Count; Cancelled=$cancelled; Message='' }
}

if ($Mode -eq 'Scan') {
    try {
        $requestXml = [System.IO.File]::ReadAllText($RequestPath, [System.Text.Encoding]::Unicode)
        $request = [System.Management.Automation.PSSerializer]::Deserialize($requestXml)
        if (-not (Test-Path -LiteralPath $request.Root -PathType Container)) { throw '録画フォルダーにアクセスできません。' }
        $scanResult = Scan-Library $request.Root $request.RangeStart $request.RangeEndExclusive $ProgressPath
        $scanXml = [System.Management.Automation.PSSerializer]::Serialize($scanResult, 6)
    }
    catch { $scanXml = [System.Management.Automation.PSSerializer]::Serialize(@{ Error=$_.Exception.ToString() }, 4) }
    $temporaryResult = $ResultPath + '.tmp'
    [System.IO.File]::WriteAllText($temporaryResult, $scanXml, [System.Text.Encoding]::Unicode)
    if (Test-Path -LiteralPath $ResultPath) { Remove-Item -LiteralPath $ResultPath -Force }
    [System.IO.File]::Move($temporaryResult, $ResultPath)
    exit
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'TSシリーズ完結チェッカー'
$form.Size = New-Object System.Drawing.Size(1050, 700)
$form.MinimumSize = New-Object System.Drawing.Size(760, 500)
$form.StartPosition = 'CenterScreen'

$top = New-Object System.Windows.Forms.Panel
$top.Dock = 'Top'; $top.Height = 108
$form.Controls.Add($top)
$pathBox = New-Object System.Windows.Forms.TextBox
$pathBox.Location = New-Object System.Drawing.Point(10, 7); $pathBox.Size = New-Object System.Drawing.Size(610, 24); $pathBox.Anchor = 'Top,Left,Right'
$pathBox.Text = ''
$top.Controls.Add($pathBox)
$browse = New-Object System.Windows.Forms.Button
$browse.Text = '参照…'; $browse.Location = New-Object System.Drawing.Point(630, 5); $browse.Size = New-Object System.Drawing.Size(72, 27); $browse.Anchor = 'Top,Right'
$top.Controls.Add($browse)
$scanButton = New-Object System.Windows.Forms.Button
$scanButton.Text = 'スキャン'; $scanButton.Location = New-Object System.Drawing.Point(710, 5); $scanButton.Size = New-Object System.Drawing.Size(72, 27); $scanButton.Anchor = 'Top,Right'
$top.Controls.Add($scanButton)
$cancelButton = New-Object System.Windows.Forms.Button
$cancelButton.Text = '中止'; $cancelButton.Location = New-Object System.Drawing.Point(790, 5); $cancelButton.Size = New-Object System.Drawing.Size(68, 27); $cancelButton.Anchor = 'Top,Right'; $cancelButton.Enabled = $false
$top.Controls.Add($cancelButton)
$search = New-Object System.Windows.Forms.TextBox
$search.Location = New-Object System.Drawing.Point(868, 7); $search.Size = New-Object System.Drawing.Size(162, 24); $search.Anchor = 'Top,Right'
$search.ForeColor = [System.Drawing.Color]::Gray; $search.Text = 'シリーズ検索'
$top.Controls.Add($search)
$rangeLabel = New-Object System.Windows.Forms.Label
$rangeLabel.Text = '期間:'; $rangeLabel.Location = New-Object System.Drawing.Point(10, 45); $rangeLabel.Size = New-Object System.Drawing.Size(42, 20)
$top.Controls.Add($rangeLabel)
$rangeChoice = New-Object System.Windows.Forms.ComboBox
$rangeChoice.DropDownStyle = 'DropDownList'; $rangeChoice.Location = New-Object System.Drawing.Point(53, 41); $rangeChoice.Size = New-Object System.Drawing.Size(145, 24)
[void]$rangeChoice.Items.Add('全期間')
[void]$rangeChoice.Items.Add('1か月以内')
[void]$rangeChoice.Items.Add('6か月以内')
[void]$rangeChoice.Items.Add('1年以内')
[void]$rangeChoice.Items.Add('期間を指定')
$rangeChoice.SelectedIndex = 4
$top.Controls.Add($rangeChoice)
$fromLabel = New-Object System.Windows.Forms.Label
$fromLabel.Text = '開始:'; $fromLabel.Location = New-Object System.Drawing.Point(210, 45); $fromLabel.Size = New-Object System.Drawing.Size(42, 20)
$top.Controls.Add($fromLabel)
$fromDate = New-Object System.Windows.Forms.DateTimePicker
$fromDate.Format = 'Short'; $fromDate.Location = New-Object System.Drawing.Point(252, 41); $fromDate.Size = New-Object System.Drawing.Size(112, 24)
$top.Controls.Add($fromDate)
$toLabel = New-Object System.Windows.Forms.Label
$toLabel.Text = '終了:'; $toLabel.Location = New-Object System.Drawing.Point(373, 45); $toLabel.Size = New-Object System.Drawing.Size(42, 20)
$top.Controls.Add($toLabel)
$toDate = New-Object System.Windows.Forms.DateTimePicker
$toDate.Format = 'Short'; $toDate.Location = New-Object System.Drawing.Point(415, 41); $toDate.Size = New-Object System.Drawing.Size(112, 24)
$top.Controls.Add($toDate)
# 初期値は直近に終了したクール末ウィンドウ（3/15-4/14, 6/15-7/14, 9/15-10/14, 12/15-1/14）。
$today = [DateTime]::Today
$bestStart = $null; $bestEnd = $null
for ($year = $today.Year - 1; $year -le $today.Year + 1; $year++) {
    foreach ($month in @(3, 6, 9, 12)) {
        $start = New-Object DateTime -ArgumentList @($year, $month, 15)
        $endMonth = $month + 1; $endYear = $year
        if ($endMonth -gt 12) { $endMonth = 1; $endYear++ }
        $end = New-Object DateTime -ArgumentList @($endYear, $endMonth, 14)
        if ($end.Date -le $today.Date -and ($null -eq $bestEnd -or $end -gt $bestEnd)) { $bestStart = $start; $bestEnd = $end }
    }
}
if ($null -ne $bestStart) {
    $fromDate.Value = $bestStart
    $toDate.Value = $bestEnd
}
$showListButton = New-Object System.Windows.Forms.Button
$showListButton.Text = '最終回済み一覧'; $showListButton.Location = New-Object System.Drawing.Point(760, 40); $showListButton.Size = New-Object System.Drawing.Size(150, 27); $showListButton.Anchor = 'Top,Right'
$top.Controls.Add($showListButton)
$exportTopButton = New-Object System.Windows.Forms.Button
$exportTopButton.Text = 'テキスト保存'; $exportTopButton.Location = New-Object System.Drawing.Point(915, 40); $exportTopButton.Size = New-Object System.Drawing.Size(115, 27); $exportTopButton.Anchor = 'Top,Right'
$top.Controls.Add($exportTopButton)
$missingInfoButton = New-Object System.Windows.Forms.Button
$missingInfoButton.Text = '番組情報なし一覧'; $missingInfoButton.Location = New-Object System.Drawing.Point(760, 73); $missingInfoButton.Size = New-Object System.Drawing.Size(150, 27); $missingInfoButton.Anchor = 'Top,Right'
$top.Controls.Add($missingInfoButton)
$completedOnly = New-Object System.Windows.Forms.CheckBox
$completedOnly.Text = '最終回録画済みのみ'; $completedOnly.Location = New-Object System.Drawing.Point(540, 43); $completedOnly.Size = New-Object System.Drawing.Size(205, 22); $completedOnly.Checked = $true
$top.Controls.Add($completedOnly)

function Update-DateControls {
    $customRange = ($rangeChoice.SelectedIndex -eq 4 -and -not $script:scanUiBusy)
    $fromLabel.Enabled = $customRange; $fromDate.Enabled = $customRange
    $toLabel.Enabled = $customRange; $toDate.Enabled = $customRange
}
$rangeChoice.Add_SelectedIndexChanged({ Update-DateControls })
Update-DateControls

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'None'; $split.SplitterDistance = 430; $split.Panel1MinSize = 240; $split.Panel2MinSize = 300
$form.Controls.Add($split)
$tree = New-Object System.Windows.Forms.TreeView
$tree.Dock = 'Fill'; $tree.HideSelection = $false; $tree.FullRowSelect = $true; $tree.CheckBoxes = $true
$split.Panel1.Controls.Add($tree)
$detail = New-Object System.Windows.Forms.TextBox
$detail.Dock = 'Fill'; $detail.Multiline = $true; $detail.ReadOnly = $true; $detail.ScrollBars = 'Vertical'; $detail.Font = New-Object System.Drawing.Font('Meiryo', 10)
$split.Panel2.Controls.Add($detail)
$actionBar = New-Object System.Windows.Forms.Panel
$actionBar.Dock = 'Top'; $actionBar.Height = 42
$split.Panel2.Controls.Add($actionBar)
$moveButton = New-Object System.Windows.Forms.Button
$moveButton.Text = 'チェック項目を移動…'; $moveButton.Location = New-Object System.Drawing.Point(8, 7); $moveButton.Size = New-Object System.Drawing.Size(145, 27)
$actionBar.Controls.Add($moveButton)
$renameButton = New-Object System.Windows.Forms.Button
$renameButton.Text = '一括リネーム…'; $renameButton.Location = New-Object System.Drawing.Point(160, 7); $renameButton.Size = New-Object System.Drawing.Size(125, 27)
$actionBar.Controls.Add($renameButton)
$clearChecks = New-Object System.Windows.Forms.Button
$clearChecks.Text = '選択解除'; $clearChecks.Location = New-Object System.Drawing.Point(292, 7); $clearChecks.Size = New-Object System.Drawing.Size(82, 27)
$actionBar.Controls.Add($clearChecks)
$bottom = New-Object System.Windows.Forms.StatusStrip
$status = New-Object System.Windows.Forms.ToolStripStatusLabel
$status.Text = '「参照…」で録画フォルダーを選んでから「スキャン」を押してください。'
$status.Spring = $true
$progressBar = New-Object System.Windows.Forms.ToolStripProgressBar
$progressBar.Style = 'Marquee'; $progressBar.MarqueeAnimationSpeed = 25; $progressBar.Visible = $false; $progressBar.Width = 120
[void]$bottom.Items.Add($status); [void]$bottom.Items.Add($progressBar); $form.Controls.Add($bottom)
function Update-MainLayout {
    if ($null -eq $split -or $null -eq $bottom -or $form.IsDisposed) { return }
    $layoutHeight = $form.ClientSize.Height - $top.Height - $bottom.Height
    if ($layoutHeight -lt 0) { $layoutHeight = 0 }
    $split.Bounds = New-Object System.Drawing.Rectangle(0, $top.Height, $form.ClientSize.Width, $layoutHeight)
}
$form.Add_Resize({ Update-MainLayout })
$form.Add_Shown({ Update-MainLayout })
Update-MainLayout
$script:records = @()
$script:scanUiBusy = $false
$script:suppressChecks = $false
$script:scanProcess = $null
$script:scanRequestPath = $null
$script:scanResultPath = $null
$script:scanProgressPath = $null
$scanTimer = New-Object System.Windows.Forms.Timer
$scanTimer.Interval = 400

function Fill-Tree($filterText) {
    if ($filterText -eq 'シリーズ検索') { $filterText = '' }
    $tree.BeginUpdate(); $tree.Nodes.Clear()
    $groups = $script:records | Group-Object -Property Series | Sort-Object Name
    foreach ($g in $groups) {
        if ($filterText -and $g.Name.IndexOf($filterText, [StringComparison]::CurrentCultureIgnoreCase) -lt 0) { continue }
        $inWindow = @($g.Group | Where-Object { $_.InRange })
        if ($inWindow.Count -eq 0) { continue }
        $finalRows = @($inWindow | Where-Object { $_.IsFinal })
        $finalRecorded = @($finalRows | Where-Object { $_.HasTs })
        if ($completedOnly.Checked -and $finalRecorded.Count -eq 0) { continue }
        if ($finalRecorded.Count -gt 0) { $mark = '【最終回録画済】' }
        elseif ($finalRows.Count -gt 0) { $mark = '【最終回情報あり・TS未確認】' }
        else { $mark = '【判定保留】' }
        $rootNode = New-Object System.Windows.Forms.TreeNode(($g.Name + '  ' + $mark))
        $rootNode.Tag = @{ Kind='series'; Name=$g.Name; Rows=$g.Group; Mark=$mark }
        $episodes = @($g.Group | Sort-Object @{Expression={ if ($null -eq $_.Episode) { 99999 } else { $_.Episode } }}, Date)
        foreach ($r in $episodes) {
            if ($null -ne $r.Episode) { $epLabel = ('第{0}話' -f $r.Episode) } else { $epLabel = '話数不明' }
            if ($r.IsFinal) { $epLabel += ' [終]' }
            if (-not $r.HasTs) { $epLabel += ' [TSなし]' }
            $leaf = New-Object System.Windows.Forms.TreeNode(($epLabel + '  ' + $r.Program))
            $leaf.Tag = @{ Kind='episode'; Record=$r }
            [void]$rootNode.Nodes.Add($leaf)
        }
        [void]$tree.Nodes.Add($rootNode)
    }
    if ($tree.Nodes.Count -eq 0) {
        if ($script:records.Count -eq 0) { $emptyText = '録画番組情報がありません。' }
        else { $emptyText = '検索条件に一致するシリーズがありません。' }
        [void]$tree.Nodes.Add((New-Object System.Windows.Forms.TreeNode($emptyText)))
    }
    $tree.EndUpdate()
    if ($tree.Nodes.Count -gt 0) {
        try {
            $tree.TopNode = $tree.Nodes[0]
            $tree.Nodes[0].EnsureVisible()
        } catch { }
    }
}

function Get-CompletedSeriesText($filterText) {
    if ($null -eq $filterText) { $filterText = $(if ($search.Text -eq 'シリーズ検索') { '' } else { $search.Text }) }
    $builder = New-Object System.Text.StringBuilder
    $groups = $script:records | Group-Object -Property Series | Sort-Object Name
    $count = 0
    foreach ($group in $groups) {
        $windowRows = @($group.Group | Where-Object { $_.InRange })
        $finalRows = @($windowRows | Where-Object { $_.IsFinal -and $_.HasTs })
        if ($finalRows.Count -eq 0) { continue }
        if ($filterText -and $group.Name.IndexOf($filterText, [StringComparison]::CurrentCultureIgnoreCase) -lt 0) { continue }
        [void]$builder.AppendLine($group.Name)
        $count++
    }
    return @{ Text=$builder.ToString(); Count=$count }
}

function Export-CompletedSeriesList($filterText) {
    if ($script:records.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('先にスキャンしてください。', '一覧出力', 'OK', 'Information') | Out-Null; return }
    $dialog = New-Object System.Windows.Forms.SaveFileDialog
    $dialog.Title = '最終回録画済みシリーズ一覧を保存'
    $dialog.Filter = 'テキストファイル (*.txt)|*.txt|すべてのファイル (*.*)|*.*'
    $dialog.FileName = '最終回録画済みシリーズ.txt'
    if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $output = Get-CompletedSeriesText $filterText
    if ($output.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('現在の期間と検索条件に合う最終回録画済みシリーズはありません。', '一覧出力', 'OK', 'Information') | Out-Null; return }
    [System.IO.File]::WriteAllText($dialog.FileName, $output.Text, (New-Object System.Text.UTF8Encoding -ArgumentList $true))
    [System.Windows.Forms.MessageBox]::Show(('{0} シリーズをテキストに保存しました。' -f $output.Count), '一覧出力', 'OK', 'Information') | Out-Null
}

function Show-CompletedSeriesList {
    if ($script:records.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('先にスキャンしてください。', '最終回シリーズ一覧', 'OK', 'Information') | Out-Null; return }
    $listForm = New-Object System.Windows.Forms.Form
    $listForm.Text = '最終回まで録画済みのシリーズ一覧'
    $listForm.Size = New-Object System.Drawing.Size(1000, 650)
    $listForm.MinimumSize = New-Object System.Drawing.Size(720, 440)
    $listForm.StartPosition = 'CenterParent'
    $listSearch = New-Object System.Windows.Forms.TextBox
    $listSearch.Dock = 'Top'; $listSearch.Height = 32
    $listSearch.Font = New-Object System.Drawing.Font('Meiryo', 12)
    $listSearch.Text = $(if ($search.Text -eq 'シリーズ検索') { '' } else { $search.Text })
    $listForm.Controls.Add($listSearch)
    $listText = New-Object System.Windows.Forms.TextBox
    $listText.Dock = 'Fill'; $listText.Multiline = $true; $listText.ReadOnly = $true; $listText.ScrollBars = 'Vertical'; $listText.WordWrap = $true
    $listText.BackColor = [System.Drawing.Color]::White
    $listText.Font = New-Object System.Drawing.Font('Meiryo', 15, [System.Drawing.FontStyle]::Regular)
    $listForm.Controls.Add($listText)
    $listButtons = New-Object System.Windows.Forms.FlowLayoutPanel
    $listButtons.Dock = 'Bottom'; $listButtons.Height = 40; $listButtons.FlowDirection = 'RightToLeft'
    $listForm.Controls.Add($listButtons)
    $listText.SendToBack(); $listButtons.BringToFront(); $listSearch.BringToFront()
    $closeList = New-Object System.Windows.Forms.Button
    $closeList.Text = '閉じる'; $closeList.Width = 90; $closeList.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $listButtons.Controls.Add($closeList)
    $saveList = New-Object System.Windows.Forms.Button
    $saveList.Text = '一覧をテキスト保存…'; $saveList.Width = 150
    $listButtons.Controls.Add($saveList)
    $script:completedListText = $listText
    $script:completedListSearch = $listSearch
    $listSearch.Add_TextChanged({ Update-CompletedSeriesText })
    $saveList.Add_Click({ Export-CompletedSeriesList $script:completedListSearch.Text })
    Update-CompletedSeriesText
    [void]$listForm.ShowDialog($form)
}

function Update-CompletedSeriesText {
    if ($null -eq $script:completedListText) { return }
    $output = Get-CompletedSeriesText $script:completedListSearch.Text
    if ($output.Count -eq 0) { $script:completedListText.Text = '該当する最終回録画済みシリーズはありません。' }
    else { $script:completedListText.Text = $output.Text }
}

function Show-MissingInfoList {
    $missingRows = @($script:records | Where-Object { $_.MetadataSource -eq 'ファイル名' })
    if ($missingRows.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('番組情報なしの録画はありません。', '番組情報なし一覧', 'OK', 'Information') | Out-Null; return }
    $diagForm = New-Object System.Windows.Forms.Form
    $diagForm.Text = '番組情報なし録画 - ファイル名解析結果'
    $diagForm.Size = New-Object System.Drawing.Size(1000, 650)
    $diagForm.MinimumSize = New-Object System.Drawing.Size(720, 440)
    $diagForm.StartPosition = 'CenterParent'
    $diagSearch = New-Object System.Windows.Forms.TextBox
    $diagSearch.Dock = 'Top'; $diagSearch.Height = 32; $diagSearch.Font = New-Object System.Drawing.Font('Meiryo', 12)
    $diagForm.Controls.Add($diagSearch)
    $diagText = New-Object System.Windows.Forms.TextBox
    $diagText.Dock = 'Fill'; $diagText.Multiline = $true; $diagText.ReadOnly = $true; $diagText.ScrollBars = 'Both'; $diagText.WordWrap = $false
    $diagText.BackColor = [System.Drawing.Color]::White; $diagText.Font = New-Object System.Drawing.Font('ＭＳ ゴシック', 11)
    $diagForm.Controls.Add($diagText)
    $diagBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $diagBar.Dock = 'Bottom'; $diagBar.Height = 42; $diagBar.FlowDirection = 'RightToLeft'
    $diagForm.Controls.Add($diagBar)
    $diagText.SendToBack(); $diagBar.BringToFront(); $diagSearch.BringToFront()
    $diagClose = New-Object System.Windows.Forms.Button
    $diagClose.Text = '閉じる'; $diagClose.Width = 90; $diagClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $diagBar.Controls.Add($diagClose)
    $diagSave = New-Object System.Windows.Forms.Button
    $diagSave.Text = '解析結果を保存…'; $diagSave.Width = 145
    $diagBar.Controls.Add($diagSave)
    $script:missingInfoRows = $missingRows
    $script:missingInfoText = $diagText
    $script:missingInfoSearch = $diagSearch
    $diagSearch.Add_TextChanged({ Update-MissingInfoText })
    $diagSave.Add_Click({
        $saveDialog = New-Object System.Windows.Forms.SaveFileDialog
        $saveDialog.Filter = 'テキストファイル (*.txt)|*.txt'
        $saveDialog.FileName = '番組情報なし録画_解析結果.txt'
        if ($saveDialog.ShowDialog($script:missingInfoText.FindForm()) -eq [System.Windows.Forms.DialogResult]::OK) {
            [System.IO.File]::WriteAllText($saveDialog.FileName, $script:missingInfoText.Text, (New-Object System.Text.UTF8Encoding -ArgumentList $true))
        }
    })
    Update-MissingInfoText
    [void]$diagForm.ShowDialog($form)
}

function Update-MissingInfoText {
    if ($null -eq $script:missingInfoText) { return }
    $filterText = $script:missingInfoSearch.Text
    $builder = New-Object System.Text.StringBuilder
    $shown = 0
    foreach ($row in $script:missingInfoRows) {
        if ($filterText -and $row.Program.IndexOf($filterText, [StringComparison]::CurrentCultureIgnoreCase) -lt 0 -and $row.Series.IndexOf($filterText, [StringComparison]::CurrentCultureIgnoreCase) -lt 0 -and $row.TsPath.IndexOf($filterText, [StringComparison]::CurrentCultureIgnoreCase) -lt 0) { continue }
        if ($null -ne $row.Episode) { $episodeLabel = ('第{0}話' -f $row.Episode) } else { $episodeLabel = '話数不明' }
        [void]$builder.AppendLine(('仮シリーズ名: {0} / {1}' -f $row.Series, $episodeLabel))
        [void]$builder.AppendLine(('番組名: {0}' -f $row.Program))
        [void]$builder.AppendLine(('ファイル: {0}' -f $row.TsPath))
        [void]$builder.AppendLine(('期間内: {0} / 最終回表示: {1}' -f $row.InRange, $row.IsFinal))
        [void]$builder.AppendLine('')
        $shown++
    }
    if ($shown -eq 0) { $script:missingInfoText.Text = '検索に一致する録画がありません。' }
    else { $script:missingInfoText.Text = ('表示 {0} 件 / 番組情報なし全 {1} 件' -f $shown, $script:missingInfoRows.Count) + "`r`n`r`n" + $builder.ToString() }
}

function Get-CheckedRecords {
    $found = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($seriesNode in $tree.Nodes) {
        foreach ($episodeNode in $seriesNode.Nodes) {
            if ($episodeNode.Checked -and $null -ne $episodeNode.Tag -and $episodeNode.Tag.Kind -eq 'episode') {
                $record = $episodeNode.Tag.Record
                if (-not $seen.ContainsKey($record.TsPath.ToLowerInvariant())) {
                    $seen[$record.TsPath.ToLowerInvariant()] = $true
                    [void]$found.Add($record)
                }
            }
        }
    }
    return ,$found
}

function Get-RelatedRecordingFiles($tsPath) {
    $folder = [System.IO.Path]::GetDirectoryName($tsPath)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($tsPath)
    $prefix = $base + '.ts'
    $related = New-Object System.Collections.ArrayList
    foreach ($file in (Get-ChildItem -LiteralPath $folder -ErrorAction Stop)) {
        if (-not $file.PSIsContainer -and ($file.Name.Equals($prefix, [StringComparison]::OrdinalIgnoreCase) -or $file.Name.StartsWith(($prefix + '.'), [StringComparison]::OrdinalIgnoreCase))) {
            [void]$related.Add($file)
        }
    }
    return ,$related
}

function New-FilePlan($records, $renameBases, $destinationOverride) {
    $plans = New-Object System.Collections.ArrayList
    $targetSet = @{}
    foreach ($record in $records) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($record.TsPath)
        if ($renameBases -and $renameBases.ContainsKey($record.TsPath)) { $newBase = $renameBases[$record.TsPath] }
        else { $newBase = $base }
        if ([string]::IsNullOrEmpty($destinationOverride)) { $destination = [System.IO.Path]::GetDirectoryName($record.TsPath) }
        else { $destination = $destinationOverride }
        $files = Get-RelatedRecordingFiles $record.TsPath
        if ($files.Count -eq 0) { throw ('関連ファイルが見つかりません: ' + $record.TsPath) }
        foreach ($file in $files) {
            $suffix = $file.Name.Substring($base.Length)
            $target = Join-Path $destination ($newBase + $suffix)
            $sourceKey = $file.FullName.ToLowerInvariant()
            $targetKey = [System.IO.Path]::GetFullPath($target).ToLowerInvariant()
            if ($targetKey -eq $sourceKey) { continue }
            if ($targetSet.ContainsKey($targetKey)) { throw ('同じ名前になるファイルがあります: ' + $target) }
            $targetSet[$targetKey] = $true
            [void]$plans.Add((New-Object PSObject -Property @{ Source=$file.FullName; Target=$target }))
        }
    }
    foreach ($plan in $plans) {
        if (Test-Path -LiteralPath $plan.Target) { throw ('移動先に同名ファイルがあります: ' + $plan.Target) }
    }
    return ,$plans
}

function Invoke-FilePlan($plans) {
    $done = New-Object System.Collections.ArrayList
    try {
        foreach ($plan in $plans) {
            Move-Item -LiteralPath $plan.Source -Destination $plan.Target -ErrorAction Stop
            [void]$done.Add($plan)
        }
    }
    catch {
        $failure = $_.Exception.Message
        for ($i = $done.Count - 1; $i -ge 0; $i--) {
            try { Move-Item -LiteralPath $done[$i].Target -Destination $done[$i].Source -ErrorAction Stop } catch { }
        }
        throw $failure
    }
}

function Show-RenameTemplateDialog {
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = '選択ファイルを一括リネーム'
    $dialog.Size = New-Object System.Drawing.Size(560, 175)
    $dialog.StartPosition = 'CenterParent'; $dialog.FormBorderStyle = 'FixedDialog'; $dialog.MaximizeBox = $false; $dialog.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = '新しい名前の形式:'; $label.Location = New-Object System.Drawing.Point(12, 16); $label.Size = New-Object System.Drawing.Size(125, 20)
    $dialog.Controls.Add($label)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Text = '{series} 第{episode}話 {date}'; $box.Location = New-Object System.Drawing.Point(140, 13); $box.Size = New-Object System.Drawing.Size(390, 24)
    $dialog.Controls.Add($box)
    $help = New-Object System.Windows.Forms.Label
    $help.Text = '使用可: {series} {episode} {date} {channel} {name}'; $help.Location = New-Object System.Drawing.Point(140, 42); $help.Size = New-Object System.Drawing.Size(390, 20)
    $dialog.Controls.Add($help)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '名前を確認'; $ok.Location = New-Object System.Drawing.Point(350, 80); $ok.Size = New-Object System.Drawing.Size(85, 28); $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dialog.Controls.Add($ok)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'キャンセル'; $cancel.Location = New-Object System.Drawing.Point(445, 80); $cancel.Size = New-Object System.Drawing.Size(85, 28); $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dialog.Controls.Add($cancel)
    $dialog.AcceptButton = $ok; $dialog.CancelButton = $cancel
    if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { return $box.Text }
    return $null
}

function Get-RenameBase($template, $record) {
    $episodeText = ''
    if ($null -ne $record.Episode) { $episodeText = '{0:D2}' -f [int]$record.Episode }
    $dateText = ''
    if ($record.Date -match '(\d{4})/(\d{1,2})/(\d{1,2})') { $dateText = '{0}{1:D2}{2:D2}' -f $matches[1], [int]$matches[2], [int]$matches[3] }
    $nameText = [System.IO.Path]::GetFileNameWithoutExtension($record.TsPath)
    $value = $template.Replace('{series}', $record.Series).Replace('{episode}', $episodeText).Replace('{date}', $dateText).Replace('{channel}', $record.Channel).Replace('{name}', $nameText)
    $value = $value -replace '第\s*話', ''
    $value = [System.Text.RegularExpressions.Regex]::Replace($value, '\s+', ' ').Trim(' ', '.', '_', '-')
    foreach ($invalid in [System.IO.Path]::GetInvalidFileNameChars()) { $value = $value.Replace($invalid, '_') }
    if ([string]::IsNullOrEmpty($value)) { throw '名前が空です。テンプレートを確認してください。' }
    return $value
}

function Set-ScanControls($busy) {
    $scanButton.Enabled = -not $busy; $browse.Enabled = -not $busy; $pathBox.Enabled = -not $busy
    $script:scanUiBusy = $busy
    $rangeChoice.Enabled = -not $busy; $search.Enabled = -not $busy; $tree.Enabled = -not $busy
    Update-DateControls
    $showListButton.Enabled = -not $busy; $exportTopButton.Enabled = -not $busy; $missingInfoButton.Enabled = -not $busy
    $cancelButton.Enabled = $busy; $progressBar.Visible = $busy
}

function Remove-ScanTemporaryFiles {
    foreach ($filePath in @($script:scanRequestPath, $script:scanResultPath, $script:scanProgressPath, ($script:scanResultPath + '.tmp'))) {
        if (-not [string]::IsNullOrEmpty($filePath)) { try { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue } catch { } }
    }
    $script:scanRequestPath = $null; $script:scanResultPath = $null; $script:scanProgressPath = $null
}

function Show-ScanResult($result) {
    if ($null -ne $result.Error) {
        Set-ScanControls $false
        $status.Text = 'スキャン失敗: ' + $result.Error
        [System.Windows.Forms.MessageBox]::Show([string]$result.Error, 'スキャンエラー', 'OK', 'Error') | Out-Null
        return
    }
    $script:records = @($result.Items)
    Fill-Tree $search.Text
    $visibleSeries = $tree.Nodes.Count
    if ($visibleSeries -eq 1 -and $null -eq $tree.Nodes[0].Tag) { $visibleSeries = 0 }
    Set-ScanControls $false
    if ($result.Message) { $status.Text = 'スキャンできません: ' + $result.Message }
    else { $status.Text = ('表示 {0} シリーズ / 期間内録画 {1} 件を確認 / 最終回候補 {2} シリーズ / 期間外の一致話を追加 / TS内EIT {3} 件 / 読取エラー {4} 件' -f $visibleSeries, $result.Eligible, $result.CompletedCandidates, $result.EitCount, $result.Errors) }
}

function Start-ScanProcess($rootPath, $rangeStart, $rangeEndExclusive) {
    $id = [Guid]::NewGuid().ToString('N')
    $tempFolder = [System.IO.Path]::GetTempPath()
    $script:scanRequestPath = Join-Path $tempFolder ('edcb-scan-' + $id + '.xml')
    $script:scanResultPath = Join-Path $tempFolder ('edcb-scan-' + $id + '.result.xml')
    $script:scanProgressPath = Join-Path $tempFolder ('edcb-scan-' + $id + '.progress.txt')
    $request = @{ Root=$rootPath; RangeStart=$rangeStart; RangeEndExclusive=$rangeEndExclusive }
    $requestXml = [System.Management.Automation.PSSerializer]::Serialize($request, 4)
    [System.IO.File]::WriteAllText($script:scanRequestPath, $requestXml, [System.Text.Encoding]::Unicode)
    $powershellPath = Join-Path ([System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::System)) 'WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $powershellPath)) { $powershellPath = 'powershell.exe' }
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $powershellPath
    $startInfo.Arguments = '-NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script:scanScriptPath + '" -Mode Scan -RequestPath "' + $script:scanRequestPath + '" -ResultPath "' + $script:scanResultPath + '" -ProgressPath "' + $script:scanProgressPath + '"'
    $startInfo.UseShellExecute = $false; $startInfo.CreateNoWindow = $true; $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $script:scanProcess = New-Object System.Diagnostics.Process
    $script:scanProcess.StartInfo = $startInfo
    if (-not $script:scanProcess.Start()) { throw 'バックグラウンドのPowerShellを起動できませんでした。' }
    Set-ScanControls $true
    $status.Text = '別プロセスでスキャン中…'
    $scanTimer.Start()
}

$scanTimer.Add_Tick({
    if ($null -eq $script:scanProcess) { $scanTimer.Stop(); return }
    if ($script:scanProcess.HasExited) {
        $scanTimer.Stop()
        $exitCode = $script:scanProcess.ExitCode
        try { $script:scanProcess.Dispose() } catch { }
        $script:scanProcess = $null
        try {
            if (Test-Path -LiteralPath $script:scanResultPath) {
                $xml = [System.IO.File]::ReadAllText($script:scanResultPath, [System.Text.Encoding]::Unicode)
                $result = [System.Management.Automation.PSSerializer]::Deserialize($xml)
                Show-ScanResult $result
            }
            else {
                Set-ScanControls $false
                $status.Text = ('スキャンプロセスが終了しました (code {0})。' -f $exitCode)
            }
        }
        catch {
            Set-ScanControls $false
            $status.Text = 'スキャン結果を読み込めません: ' + $_.Exception.Message
            [System.Windows.Forms.MessageBox]::Show($_.Exception.ToString(), 'スキャン結果エラー', 'OK', 'Error') | Out-Null
        }
        Remove-ScanTemporaryFiles
    }
    elseif (Test-Path -LiteralPath $script:scanProgressPath) {
        try { $status.Text = [System.IO.File]::ReadAllText($script:scanProgressPath, [System.Text.Encoding]::Unicode) } catch { }
    }
})
$form.Add_FormClosing({
    if ($null -ne $script:scanProcess) {
        try { if (-not $script:scanProcess.HasExited) { $script:scanProcess.Kill() } } catch { }
        try { $script:scanProcess.Dispose() } catch { }
        $script:scanProcess = $null
        $scanTimer.Stop(); Remove-ScanTemporaryFiles
    }
})

$scanButton.Add_Click({
    $rootPath = $pathBox.Text.Trim()
    if ([string]::IsNullOrEmpty($rootPath)) { [System.Windows.Forms.MessageBox]::Show('録画フォルダーを指定してください。', 'スキャン', 'OK', 'Warning') | Out-Null; return }
    $rangeStart = $null; $rangeEndExclusive = $null
    if ($rangeChoice.SelectedIndex -eq 1) { $rangeStart = [DateTime]::Today.AddMonths(-1); $rangeEndExclusive = [DateTime]::Today.AddDays(1) }
    elseif ($rangeChoice.SelectedIndex -eq 2) { $rangeStart = [DateTime]::Today.AddMonths(-6); $rangeEndExclusive = [DateTime]::Today.AddDays(1) }
    elseif ($rangeChoice.SelectedIndex -eq 3) { $rangeStart = [DateTime]::Today.AddYears(-1); $rangeEndExclusive = [DateTime]::Today.AddDays(1) }
    elseif ($rangeChoice.SelectedIndex -eq 4) {
        if ($fromDate.Value.Date -gt $toDate.Value.Date) { [System.Windows.Forms.MessageBox]::Show('開始日は終了日より前の日付にしてください。', '期間指定', 'OK', 'Warning') | Out-Null; return }
        $rangeStart = $fromDate.Value.Date; $rangeEndExclusive = $toDate.Value.Date.AddDays(1)
    }
    $status.Text = '指定期間の最終回候補を検索しています…'; $form.Refresh()
    try { Start-ScanProcess $rootPath $rangeStart $rangeEndExclusive }
    catch {
        Set-ScanControls $false
        $status.Text = 'スキャンを開始できませんでした: ' + $_.Exception.Message
    }
})
$cancelButton.Add_Click({
    if ($null -ne $script:scanProcess -and -not $script:scanProcess.HasExited) {
        try { $script:scanProcess.Kill(); [void]$script:scanProcess.WaitForExit(1500) } catch { }
        try { $script:scanProcess.Dispose() } catch { }
        $script:scanProcess = $null
        $scanTimer.Stop(); Remove-ScanTemporaryFiles; Set-ScanControls $false
        $status.Text = 'スキャンを中止しました。'
    }
})
$browse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '録画フォルダーを選択'
    if (Test-Path -LiteralPath $pathBox.Text) { $dlg.SelectedPath = $pathBox.Text }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $pathBox.Text = $dlg.SelectedPath }
})
$search.Add_GotFocus({ if ($search.Text -eq 'シリーズ検索') { $search.Text = ''; $search.ForeColor = [System.Drawing.Color]::Black } })
$search.Add_LostFocus({ if (-not $search.Text) { $search.Text = 'シリーズ検索'; $search.ForeColor = [System.Drawing.Color]::Gray } })
$search.Add_TextChanged({ if ($script:records.Count -gt 0) { $q = $search.Text; if ($q -eq 'シリーズ検索') { $q = '' }; Fill-Tree $q } })
$completedOnly.Add_CheckedChanged({ if ($script:records.Count -gt 0) { Fill-Tree $search.Text } })
$tree.Add_AfterCheck({
    if ($script:suppressChecks) { return }
    if ($null -ne $_.Node.Tag -and $_.Node.Tag.Kind -eq 'series') {
        $script:suppressChecks = $true
        foreach ($child in $_.Node.Nodes) { $child.Checked = $_.Node.Checked }
        $script:suppressChecks = $false
    }
})
$clearChecks.Add_Click({
    $script:suppressChecks = $true
    foreach ($seriesNode in $tree.Nodes) {
        $seriesNode.Checked = $false
        foreach ($child in $seriesNode.Nodes) { $child.Checked = $false }
    }
    $script:suppressChecks = $false
})
$showListButton.Add_Click({ Show-CompletedSeriesList })
$exportTopButton.Add_Click({ Export-CompletedSeriesList $null })
$missingInfoButton.Add_Click({ Show-MissingInfoList })
$tree.Add_AfterSelect({
    $node = $tree.SelectedNode
    if ($null -eq $node -or $null -eq $node.Tag) { return }
    if ($node.Tag.Kind -eq 'series') {
        $info = $node.Tag
        $detail.Text = $info.Name + "`r`n" + $info.Mark + "`r`n録画済みファイル数: " + @($info.Rows | Where-Object { $_.HasTs }).Count + "`r`n`r`n各話を選択すると番組情報とファイルを開けます。"
    } else {
        $r = $node.Tag.Record
        $sourceLabel = $r.MetadataSource
        if ($r.MetadataSource -eq '番組情報') { $sourceLabel = '番組情報: ' + $r.Sidecar }
        $detail.Text = ('番組: {0}{1}放送局: {2}{1}放送日時: {3}{1}最終回表示: {4}{1}情報源: {6}{1}番組内容: {7}{1}TSファイル: {5}' -f $r.Program, "`r`n", $r.Channel, $r.Date, $(if ($r.IsFinal) {'あり'} else {'なし'}), $r.TsPath, $sourceLabel, $r.EitDescription)
    }
})
$tree.Add_NodeMouseDoubleClick({
    $n = $_.Node
    if ($null -ne $n.Tag -and $n.Tag.Kind -eq 'episode') {
        $p = $n.Tag.Record.TsPath
        if (Test-Path -LiteralPath $p) { Start-Process -FilePath $p }
        else { [System.Windows.Forms.MessageBox]::Show('対応するTSファイルが見つかりません。', 'ファイルを開く', 'OK', 'Information') | Out-Null }
    }
})
$moveButton.Add_Click({
    $selected = Get-CheckedRecords
    if ($selected.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('移動する話にチェックを入れてください。シリーズ名にチェックすると、そのシリーズ内の話をまとめて選べます。', '一括移動', 'OK', 'Information') | Out-Null; return }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '選択した録画と関連ファイルの移動先'
    if (Test-Path -LiteralPath $pathBox.Text) { $dlg.SelectedPath = $pathBox.Text }
    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    try {
        $plan = New-FilePlan -records $selected -renameBases $null -destinationOverride $dlg.SelectedPath
        if ($plan.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('移動するファイルはありません。', '一括移動', 'OK', 'Information') | Out-Null; return }
        $answer = [System.Windows.Forms.MessageBox]::Show(('選択した {0} 話の関連ファイル {1} 個を移動します。関連ファイルも一緒に移動します。心配な場合は先にバックアップを取ってください。続けますか？' -f $selected.Count, $plan.Count), '一括移動の確認', 'YesNo', 'Question')
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        Invoke-FilePlan -plans $plan
        [System.Windows.Forms.MessageBox]::Show('移動しました。', '一括移動', 'OK', 'Information') | Out-Null
        $scanButton.PerformClick()
    }
    catch { [System.Windows.Forms.MessageBox]::Show(('移動できませんでした。' + "`r`n" + $_.Exception.Message), '一括移動', 'OK', 'Error') | Out-Null }
})
$renameButton.Add_Click({
    $selected = Get-CheckedRecords
    if ($selected.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('リネームする話にチェックを入れてください。', '一括リネーム', 'OK', 'Information') | Out-Null; return }
    $template = Show-RenameTemplateDialog
    if ([string]::IsNullOrEmpty($template)) { return }
    try {
        $renameBases = @{}
        $preview = New-Object System.Text.StringBuilder
        $previewCount = 0
        foreach ($record in $selected) {
            $newBase = Get-RenameBase $template $record
            $renameBases[$record.TsPath] = $newBase
            if ($previewCount -lt 5) { [void]$preview.AppendLine(([System.IO.Path]::GetFileNameWithoutExtension($record.TsPath) + '  →  ' + $newBase)); $previewCount++ }
        }
        $plan = New-FilePlan -records $selected -renameBases $renameBases -destinationOverride $null
        if ($plan.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show('名前を変更するファイルはありません。', '一括リネーム', 'OK', 'Information') | Out-Null; return }
        if ($selected.Count -gt 5) { [void]$preview.AppendLine(('ほか {0} 話' -f ($selected.Count - 5))) }
        $message = ('選択した {0} 話の関連ファイル {1} 個をリネームします。実行前にバックアップを取ることをおすすめします。' -f $selected.Count, $plan.Count) + "`r`n`r`n" + $preview.ToString() + "`r`n実行しますか？"
        $answer = [System.Windows.Forms.MessageBox]::Show($message, '一括リネームの確認', 'YesNo', 'Question')
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        Invoke-FilePlan -plans $plan
        [System.Windows.Forms.MessageBox]::Show('リネームしました。', '一括リネーム', 'OK', 'Information') | Out-Null
        $scanButton.PerformClick()
    }
    catch { [System.Windows.Forms.MessageBox]::Show(('リネームできませんでした。' + "`r`n" + $_.Exception.Message), '一括リネーム', 'OK', 'Error') | Out-Null }
})
[void]$form.ShowDialog()
