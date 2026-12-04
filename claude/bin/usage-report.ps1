# Intent: measure Line's harness usage and the cost and coverage of packet lessons.
# Status: read-only report. Next: compare feature totals at the weekly review.
# Blockers: absent logs limit attribution. Confidence: see usage-report-selftest.ps1.
param(
    [string]$Since, [string]$Until, [switch]$Json, [string]$OutFile,
    [string]$RunsDir = (Join-Path $HOME '.claude/state/runs'),
    [string[]]$CodexHomes,
    [string]$ClaudeProjectsDir = (Join-Path $HOME '.claude/projects'),
    [string]$JudgeRunsFile = (Join-Path $(if ($env:JUDGE_COUNCIL_STATE) { $env:JUDGE_COUNCIL_STATE } else { Join-Path $HOME '.claude/state' }) 'judge-runs.jsonl'),
    [string]$ReviewsFile = (Join-Path $HOME '.claude/state/reviews.jsonl'),
    [string]$FindingsFile = (Join-Path $HOME '.claude/state/findings.jsonl'),
    [string]$Ontology = (Join-Path $HOME '.claude/ontology/harness.ontology.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$culture = [cultureinfo]::InvariantCulture
try {
    if ($args.Count) { throw 'unknown argument' }
    $now = [datetime]::Now
    $localStart = if ($PSBoundParameters.ContainsKey('Since')) { [datetime]::ParseExact($Since,'yyyy-MM-dd',$culture) } else { $now.Date.AddDays(-7) }
    $localEnd = if ($PSBoundParameters.ContainsKey('Until')) { [datetime]::ParseExact($Until,'yyyy-MM-dd',$culture).AddDays(1) } else { $now }
    $start = $localStart.ToUniversalTime()
    $end = $localEnd.ToUniversalTime()
    if ($start -ge $end) { throw 'invalid window' }
    $previous = $start.Subtract($end - $start)
} catch {
    [Console]::Error.WriteLine('usage-report: invalid arguments or date window (expected yyyy-MM-dd).')
    exit 1
}

# The Windows PowerShell JSON decoder uses this framework serializer. Keeping a
# single instance avoids a cmdlet pipeline and PSObject conversion per log line.
Add-Type -AssemblyName System.Web.Extensions
$decoder = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$decoder.MaxJsonLength = [int]::MaxValue
# Use the Windows JSON reader for the large event streams. It validates every
# line without converting every nested tool result or prompt to managed objects.
$eventReader = [Windows.Data.Json.JsonObject,Windows.Data.Json,ContentType=WindowsRuntime]
$issues = [ordered]@{}
$titles = 'Codex worker runs','Codex all sessions','Claude subagents','Judge council','Ontology','Review gates'
foreach ($title in $titles) { $issues[$title] = New-Object 'Collections.Generic.HashSet[string]' }
$malformed = 0
function SourceIssue($title,$path,$failure) {
    $ex = $failure.Exception.GetBaseException()
    $label = if ($ex -is [IO.FileNotFoundException] -or $ex -is [IO.DirectoryNotFoundException]) { 'source missing' } else { 'unreadable' }
    [void]$issues[$title].Add("${label}: $path")
}
function Children($path,$title,$pattern='*',[switch]$Files) {
    try {
        if ($Files) { [IO.Directory]::GetFiles($path,$pattern) }
        else { [IO.Directory]::GetDirectories($path,$pattern) }
    } catch { SourceIssue $title $path $_ }
}
function OpenSource($path) {
    # A recorded packet path or override must never turn into a credential read.
    if ([IO.Path]::GetFileName($path) -match '^(?:auth\.json|\.env(?:\..*)?|credentials(?:\.json)?|.*\.(?:pem|key|pfx))$') { throw 'excluded source' }
    $stream = [IO.File]::Open($path,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    New-Object IO.StreamReader($stream,[Text.Encoding]::UTF8,$true,65536)
}
function ReadDocument($path,$title) {
    try {
        $reader = OpenSource $path
        try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
        try {
            $document = $decoder.DeserializeObject($body)
            if ($document -isnot [Collections.IDictionary]) { throw 'expected JSON object' }
            return $document
        }
        catch { $script:malformed++; throw }
    } catch { SourceIssue $title $path $_ }
}
function UtcTime($value) {
    $time = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$value,$culture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$time)) { $time.UtcDateTime }
}
function ReadLedger($path,$title,$visit) {
    try {
        $reader = OpenSource $path
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                try { $row = $decoder.DeserializeObject($line) } catch { $script:malformed++; continue }
                if ($row -is [Collections.IDictionary]) { & $visit $row } else { $script:malformed++ }
            }
        } finally { $reader.Dispose() }
    } catch { SourceIssue $title $path $_ }
}
function SafeLabel($value) {
    if ([string]$value -match '^[\w.-]+$') { return [string]$value }
    '(none)'
}

$workers = @{}
$runSessions = @{}
$allIds = @{}
$packets = @{}
$footprint = [ordered]@{packets=0;withBlock=0;chars=0L;estimate=0L;categories=@()}
function Packet($path) {
    $info = @{feature='(none)';tier='(none)';type='(none)';exists=$false;block=$false;chars=0}
    if (!$path) { return $info }
    if ($packets.ContainsKey($path)) { return $packets[$path] }
    try {
        $reader = OpenSource $path
        try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $info.exists = $true
        # Metadata precedes the body of the packet. Examples inside GOAL or
        # later sections must not classify an otherwise unmarked packet.
        $header = ([regex]'(?m)^(?:GOAL|BUSINESS REASON|SUCCESS CRITERIA|FILES):').Split($body,2)[0]
        foreach ($field in 'feature','tier','type') {
            if ($header -match "(?im)^${field}:[ \t]*([\w.-]+)[ \t]*\r?$") { $info[$field] = $Matches[1] }
        }
        $block = [regex]::Match($body,'(?ms)^KNOWN PITFALLS:[^\n]*(?:\n|\z).*?(?=^[A-Z][A-Z /-]+:|\z)')
        $info.block = $block.Success
        $info.chars = $block.Length
    } catch {
        SourceIssue $titles[0] $path $_
        SourceIssue $titles[4] $path $_
    }
    $packets[$path] = $info
    $info
}

foreach ($folder in (Children $RunsDir $titles[0])) {
    $run = ReadDocument (Join-Path $folder run.json) $titles[0]
    if (!$run -or ($run['engine'] -and $run['engine'] -ne 'codex')) { continue }
    $stamp = UtcTime $run['startedUtc']
    if (!$stamp -or $stamp -lt $start -or $stamp -ge $end) { continue }
    $p = Packet $run['specFile']
    if ($p.exists) { $footprint.packets++; $footprint.chars += $p.chars; if ($p.block) { $footprint.withBlock++ } }
    $mode = if ($run['sandboxMode'] -eq 'read-only') { 'read-only' } else { 'write' }
    $key = $p.feature,$p.tier,$p.type,$mode -join '|'
    if (!$workers.ContainsKey($key)) {
        $workers[$key] = [ordered]@{feature=$p.feature;tier=$p.tier;type=$p.type;sandbox=$mode;runs=0;withTokens=0;noSession=0;input=0L;cached=0L;output=0L;total=0L}
    }
    $group = $workers[$key]
    $group.runs++
    $sessionPath = Join-Path $folder session.txt
    $sid = ''
    try {
        $reader = OpenSource $sessionPath
        try { $sid = ([string]$reader.ReadLine()).Trim() } finally { $reader.Dispose() }
    } catch { SourceIssue $titles[0] $sessionPath $_ }
    if (!$sid) { $group.noSession++; continue }
    $allIds[$sid] = $true
    $runHome = ([string]$run['accountHome']).TrimEnd('\','/')
    $sessionKey = "$runHome|$sid"
    if (!$runSessions.ContainsKey($sessionKey)) { $runSessions[$sessionKey] = New-Object Collections.ArrayList }
    [void]$runSessions[$sessionKey].Add($group)
}
$footprint.estimate = [long][math]::Ceiling($footprint.chars/4)

function RolloutUsage($path) {
    try {
        $reader = OpenSource $path
        $last = $null
        $record = $null
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if (!$eventReader::TryParse($line,[ref]$record)) { $script:malformed++; continue }
                if ($record.GetNamedString('type','') -ne 'event_msg') { continue }
                $payload = $record.GetNamedObject('payload',$null)
                if (!$payload -or $payload.GetNamedString('type','') -ne 'token_count') { continue }
                $info = $payload.GetNamedValue('info',$null)
                if (!$info -or $info.ValueType -ne 'Object') { continue }
                $usage = $info.GetObject().GetNamedValue('total_token_usage',$null)
                if ($usage -and $usage.ValueType -eq 'Object') { $last = $usage }
            }
        } finally { $reader.Dispose() }
        if ($last) { return $decoder.DeserializeObject($last.Stringify()) }
    } catch { SourceIssue $titles[1] $path $_ }
}
if (!$PSBoundParameters.ContainsKey('CodexHomes')) {
    $CodexHomes = @((Join-Path $HOME '.codex')) + @(Children (Join-Path $HOME '.codex-accounts') $titles[1])
}
$sessions = @(foreach ($label in 'codex-do runs','other','total') { [ordered]@{source=$label;sessions=0;withTokens=0;total=0L} })
$firstDay = $localStart.Date
$lastDay = $localEnd.AddTicks(-1).Date
$workerTotals = @{}
foreach ($accountPath in ($CodexHomes | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\','/') } | Sort-Object -Unique)) {
    $base = Join-Path $accountPath sessions
    foreach ($year in (Children $base $titles[1])) {
        $y = [IO.Path]::GetFileName($year)
        if ($y -notmatch '^\d{4}$' -or [int]$y -lt $firstDay.Year -or [int]$y -gt $lastDay.Year) { continue }
        foreach ($month in (Children $year $titles[1])) {
            $m = [IO.Path]::GetFileName($month)
            if ($m -notmatch '^\d{2}$' -or "$y$m" -lt $firstDay.ToString('yyyyMM') -or "$y$m" -gt $lastDay.ToString('yyyyMM')) { continue }
            foreach ($day in (Children $month $titles[1])) {
                $d = [IO.Path]::GetFileName($day)
                $date = [datetime]::MinValue
                if (![datetime]::TryParseExact("$y$m$d",'yyyyMMdd',$culture,'None',[ref]$date) -or $date -lt $firstDay -or $date -gt $lastDay) { continue }
                foreach ($path in (Children $day $titles[1] 'rollout-*.jsonl' -Files)) {
                    $sid = ''
                    if ([IO.Path]::GetFileName($path) -match '-([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\.jsonl$') { $sid = $Matches[1] }
                    $bucket = if ($allIds.ContainsKey($sid)) { 0 } else { 1 }
                    $usage = RolloutUsage $path
                    foreach ($i in $bucket,2) {
                        $sessions[$i].sessions++
                        if ($usage) { $sessions[$i].withTokens++; $sessions[$i].total += [long]$usage['total_tokens'] }
                    }
                    if (!$usage) { continue }
                    foreach ($rk in "$accountPath|$sid","|$sid") {
                        if ($runSessions.ContainsKey($rk) -and (!$workerTotals.ContainsKey($rk) -or $path -gt $workerTotals[$rk].path)) {
                            $workerTotals[$rk] = @{path=$path;usage=$usage}
                        }
                    }
                }
            }
        }
    }
}
# Touch-up 2026-12-04 (supervisor L3): a resumed run writes to its first rollout, which can sit in a date folder
# before the window; look up unmatched worker sessions across the whole account tree.
foreach ($rk in @($runSessions.Keys)) {
    if ($workerTotals.ContainsKey($rk)) { continue }
    $runHome, $sid = $rk -split '\|', 2
    $homes = if ($runHome) { @($runHome) } else { @($CodexHomes) }
    foreach ($h in $homes) {
        $hit = Get-ChildItem -LiteralPath (Join-Path $h sessions) -Recurse -File -Filter "rollout-*$sid.jsonl" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if (!$hit) { continue }
        $usage = RolloutUsage $hit.FullName
        if ($usage) { $workerTotals[$rk] = @{path=$hit.FullName;usage=$usage}; break }
    }
}
foreach ($rk in $workerTotals.Keys) {
    $usage = $workerTotals[$rk].usage
    foreach ($group in $runSessions[$rk]) {
        $group.withTokens++
        $group.input += [long]$usage['input_tokens']
        $group.cached += [long]$usage['cached_input_tokens']
        $group.output += [long]$usage['output_tokens']
        $group.total += [long]$usage['total_tokens']
    }
}

$agents = @{}
function CountAgent($path) {
    $messages = New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $firstUser = $false
    $fable = $false
    $selected = $false
    $reason = ''
    $record = $null
    try {
        $reader = OpenSource $path
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if (!$eventReader::TryParse($line,[ref]$record)) { $script:malformed++; continue }
                $kind = $record.GetNamedString('type','')
                if ($kind -eq 'user' -and !$firstUser) {
                    $firstUser = $true
                    $message = $decoder.DeserializeObject($line)['message']
                    if (!$message) { continue }
                    foreach ($part in $message['content']) {
                        $prompt = if ($part -is [string]) { $part } elseif ($part -is [Collections.IDictionary]) { $part['text'] }
                        if ($prompt -cmatch '(?m)^\s*(FABLE|CLAUDE)-OK:[ \t]*(\S+)') {
                            $reason = $Matches[1].ToLowerInvariant() + ':' + $Matches[2]
                            break
                        }
                    }
                }
                if ($kind -ne 'assistant') { continue }
                if (!$selected) {
                    $stamp = [datetimeoffset]::MinValue
                    if ([datetimeoffset]::TryParse($record.GetNamedString('timestamp',''),$culture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$stamp)) {
                        $selected = $stamp.UtcDateTime -ge $start -and $stamp.UtcDateTime -lt $end
                    }
                }
                $message = $record.GetNamedObject('message',$null)
                if (!$message) { continue }
                if ($message.GetNamedString('model','') -like '*fable*') { $fable = $true }
                $id = $message.GetNamedString('id','')
                if ($id) { $messages[$id] = $message.GetNamedValue('usage',$null) }
            }
        } finally { $reader.Dispose() }
    } catch { SourceIssue $titles[2] $path $_; return }
    if (!$selected) { return }
    if (!$reason) { $reason = if ($fable) { 'fable:unmarked' } else { 'other' } }
    if (!$agents.ContainsKey($reason)) { $agents[$reason] = [ordered]@{reason=$reason;subagents=0;input=0L;cacheWrite=0L;cacheRead=0L;output=0L} }
    $g = $agents[$reason]
    $g.subagents++
    foreach ($usage in $messages.Values) {
        if (!$usage -or $usage.ValueType -ne 'Object') { continue }
        $counts = $usage.GetObject()
        $g.input += [long]$counts.GetNamedNumber('input_tokens',0)
        $g.cacheWrite += [long]$counts.GetNamedNumber('cache_creation_input_tokens',0)
        $g.cacheRead += [long]$counts.GetNamedNumber('cache_read_input_tokens',0)
        $g.output += [long]$counts.GetNamedNumber('output_tokens',0)
    }
}
foreach ($project in (Children $ClaudeProjectsDir $titles[2])) {
    foreach ($session in (Children $project $titles[2])) {
        foreach ($dir in (Children $session $titles[2] subagents)) {
            foreach ($path in (Children $dir $titles[2] 'agent-*.jsonl' -Files)) { CountAgent $path }
        }
    }
}

$judges = @{}
ReadLedger $JudgeRunsFile $titles[3] {
    param($row)
    $stamp = UtcTime $row['utc']
    if (!$stamp -or $stamp -lt $start -or $stamp -ge $end) { return }
    $mode = SafeLabel $row['mode']
    $tier = SafeLabel $row['tier']
    $key = "$mode|$tier"
    if (!$judges.ContainsKey($key)) { $judges[$key] = [ordered]@{mode=$mode;tier=$tier;runs=0;withTokens=0;input=0L;cached=0L;output=0L} }
    $g = $judges[$key]
    $g.runs++
    if ($row['tokens']) {
        $g.withTokens++
        foreach ($field in 'input','cached','output') { $g[$field] += [long]$row['tokens'][$field] }
    }
}

$categories = @{}
$lessons = ReadDocument $Ontology $titles[4]
if ($lessons) {
    foreach ($lesson in $lessons['lessons']) {
        if ($lesson['status'] -ne 'certified' -or !$lesson['category']) { continue }
        $category = SafeLabel $lesson['category']
        $categories[$category] = @{current=@{};previous=@{}}
    }
}
ReadLedger $FindingsFile $titles[4] {
    param($row)
    if (($row.ContainsKey('kind') -and $row['kind'] -ne 'finding') -or !$row['specFile'] -or !$categories.ContainsKey([string]$row['category'])) { return }
    $stamp = UtcTime $row['utc']
    if (!$stamp -or $stamp -lt $previous -or $stamp -ge $end) { return }
    $period = if ($stamp -ge $start) { 'current' } else { 'previous' }
    $specs = $categories[$row['category']][$period]
    $specs[[string]$row['specFile']]++
}
$footprint.categories = @(foreach ($category in ($categories.Keys | Sort-Object)) {
    $g = [ordered]@{category=$category}
    foreach ($period in 'current','previous') {
        $specs = $categories[$category][$period]
        $count = 0
        foreach ($n in $specs.Values) { $count += $n }
        $g["${period}Findings"] = $count
        $g["${period}Specs"] = $specs.Count
        $g["${period}Rate"] = if ($specs.Count) { $count / $specs.Count }
    }
    $g.changePercent = if ($null -ne $g.currentRate -and $g.previousRate) { 100 * ($g.currentRate/$g.previousRate - 1) }
    $g
})
$reviews = [ordered]@{count=0;gates=@()}
$gates = @{}
ReadLedger $ReviewsFile $titles[5] {
    param($row)
    $stamp = UtcTime $row['utc']
    if (!$stamp -or $stamp -lt $start -or $stamp -ge $end) { return }
    $reviews.count++
    if (!$row['gates']) { return }
    foreach ($name in $row['gates'].Keys) {
        $gate = SafeLabel $name
        if (!$gates.ContainsKey($gate)) { $gates[$gate] = [ordered]@{gate=$gate;PASS=0;WARN=0;FAIL=0;SKIP=0;other=0} }
        $status = [string]$row['gates'][$name]
        if ($status -cnotin 'PASS','WARN','FAIL','SKIP') { $status = 'other' }
        $gates[$gate][$status]++
    }
}
function SortedRows($groups) {
    foreach ($key in ($groups.Keys | Sort-Object)) { $groups[$key] }
}
$reviews.gates = @(SortedRows $gates)
$result = [ordered]@{
    sinceUtc=$start.ToString('s',$culture)+'Z'; untilUtcExclusive=$end.ToString('o',$culture).TrimEnd('Z')+'Z'
    workerRuns=@(SortedRows $workers); allSessions=$sessions; subagents=@(SortedRows $agents)
    judges=@(SortedRows $judges); ontology=$footprint; reviews=$reviews; malformed=$malformed; sources=$issues
}

function Table($rows,[string[]]$fields,[string[]]$labels) {
    '| ' + ($labels -join ' | ') + ' |'
    '| ' + (($fields | ForEach-Object { '---' }) -join ' | ') + ' |'
    foreach ($row in $rows) {
        $cells = foreach ($field in $fields) {
            $value = $row[$field]
            if ($null -eq $value) { 'n/a' }
            elseif ($field -like '*Rate') { $value.ToString('N2',$culture) }
            elseif ($field -eq 'changePercent') { $value.ToString('#,0.##',$culture) + '%' }
            elseif ($value -is [ValueType]) { $value.ToString('N0',$culture) }
            else { ([string]$value).Replace('|','\|') }
        }
        '| ' + ($cells -join ' | ') + ' |'
    }
}
function Heading($title) {
    ''
    "## $title"
    ''
    foreach ($issue in ($issues[$title] | Sort-Object)) { $issue }
    if ($issues[$title].Count) { '' }
}
function Markdown {
    "# Usage report"
    ''
    "UTC window [$($result.sinceUtc), $($result.untilUtcExclusive)). Malformed records skipped: $($malformed.ToString('N0',$culture))."
    Heading $titles[0]
    Table $result.workerRuns @('feature','tier','type','sandbox','runs','withTokens','noSession','input','cached','output','total') @('Feature','Tier','Type','Sandbox','Runs','With tokens','No session','Input','Cached input','Output','Total')
    Heading $titles[1]
    Table $sessions @('source','sessions','withTokens','total') @('Source','Sessions','With tokens','Total tokens')
    Heading $titles[2]
    Table $result.subagents @('reason','subagents','input','cacheWrite','cacheRead','output') @('Reason','Subagents','Input','Cache write','Cache read','Output')
    Heading $titles[3]
    Table $result.judges @('mode','tier','runs','withTokens','input','cached','output') @('Mode','Tier','Runs','With tokens','Input','Cached','Output')
    Heading $titles[4]
    Table @($footprint) @('packets','withBlock','chars','estimate') @('Packets','With block','Block characters','Tokens (estimate)')
    ''
    Table $footprint.categories @('category','currentFindings','currentSpecs','currentRate','previousFindings','previousSpecs','previousRate','changePercent') @('Category','Findings','Specs','Findings/spec','Previous findings','Previous specs','Previous findings/spec','Change')
    Heading $titles[5]
    "Reviews: $($reviews.count.ToString('N0',$culture))"
    ''
    Table $reviews.gates @('gate','PASS','WARN','FAIL','SKIP','other') @('Gate','PASS','WARN','FAIL','SKIP','Other')
}

if ($Json) { $outputText = ConvertTo-Json -InputObject $result -Depth 8 } else { $outputText = (Markdown) -join [Environment]::NewLine }
if ($OutFile) {
    try {
        $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
        $dir = [IO.Path]::GetDirectoryName($destination)
        if ($destination.StartsWith("$HOME\.codex",[StringComparison]::OrdinalIgnoreCase)) { throw 'protected output' }
        $protectedDirs = @($RunsDir,$ClaudeProjectsDir,(Join-Path $HOME '.claude'),(Join-Path $HOME '.codex'),(Join-Path $HOME '.codex-accounts')) + $CodexHomes
        foreach ($source in $protectedDirs) {
            $prefix = [IO.Path]::GetFullPath($source).TrimEnd('\','/')+'\'
            if ($destination.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'protected output' }
        }
        foreach ($source in (@($FindingsFile,$ReviewsFile,$JudgeRunsFile,$Ontology) + @($packets.Keys))) {
            if ($destination -eq [IO.Path]::GetFullPath($source)) { throw 'protected output' }
        }
        for ($parent = [IO.DirectoryInfo]$dir; $parent; $parent = $parent.Parent) {
            if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'redirected output directory' }
        }
        # Replace the directory entry so an existing hard link cannot write through to a source.
        $temp = Join-Path $dir ([guid]::NewGuid().ToString('N')+'.tmp')
        try {
            [IO.File]::WriteAllText($temp,$outputText+[Environment]::NewLine,(New-Object Text.UTF8Encoding($false)))
            if ([IO.File]::Exists($destination)) {
                [IO.File]::Replace($temp,$destination,[System.Management.Automation.Language.NullString]::Value)
            } else { [IO.File]::Move($temp,$destination) }
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    } catch { [Console]::Error.WriteLine('usage-report: cannot write report to requested path.'); exit 1 }
} else { $outputText }
exit 0
