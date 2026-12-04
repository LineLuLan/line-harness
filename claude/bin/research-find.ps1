# Intent: find Line's prior research with its question, evidence and age.
# Status: local snapshot lookup. Next: check the labeled sources before reuse.
# Blockers: none. Confidence: the selftest covers joins, folding and stale dates.
param([string]$Query, [string]$Tag, [switch]$Json)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Fold-Text([string]$value) {
    $folded = $value.ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
    return ([regex]::Replace($folded, '\p{M}', '')).Replace([char]0x0111, [char]'d')
}

try {
    if ([string]::IsNullOrWhiteSpace($Query)) { throw 'Query must contain at least one word.' }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    [Console]::OutputEncoding = $utf8
    $objects = (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $PSScriptRoot '../ontology/harness.ontology.json'), $utf8))).objects
    $days = $objects.research.staleAfterDays
    if ($days -isnot [int] -or $days -lt 0) { throw 'Invalid ontology rule objects.research.staleAfterDays.' }
    $store = $env:RESEARCH_STORE
    if ([string]::IsNullOrWhiteSpace($store)) {
        $store = ($objects.artifacts | Where-Object id -eq 'research').file
    }
    $store = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($store)
    $words = (Fold-Text $Query.Trim()) -split '\s+'
    $wantedTag = Fold-Text $Tag
    $cutoff = (Get-Date).ToUniversalTime().Date.AddDays(-$days).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $records = [Collections.Generic.List[object]]::new()
    $byId = @{}
    $byQuestion = @{}
    $latestStatus = @{}
    if ([IO.File]::Exists($store)) {
        # Share delete access so a writer can publish the next snapshot while
        # this handle continues reading the complete version it opened.
        $stream = [IO.File]::Open($store, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $reader = [IO.StreamReader]::new($stream, $utf8)
            try {
                while ($null -ne ($line = $reader.ReadLine())) {
                    $row = ConvertFrom-Json $line
                    if ($row.kind -eq 'status') {
                        $prior = $latestStatus[$row.questionId]
                        if ($null -eq $prior -or [string]::CompareOrdinal($row.utc, $prior.utc) -ge 0) {
                            $latestStatus[$row.questionId] = $row
                        }
                        continue
                    }
                    $byId.Add($row.id, $row)
                    if ($row.kind -eq 'source') {
                        if (-not $byQuestion.ContainsKey($row.questionId)) {
                            $byQuestion[$row.questionId] = [Collections.Generic.List[object]]::new()
                        }
                        $byQuestion[$row.questionId].Add($row)
                    } else { $records.Add($row) }
                }
            } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    }
    foreach ($change in $latestStatus.Values) {
        $byId[$change.questionId].status = $change.status
    }
    $hits = foreach ($row in $records) {
        $question = if ($row.kind -eq 'claim') { $byId[$row.questionId] } else { $row }
        $tags = @(foreach ($item in $question.tags) { Fold-Text $item })
        if ($wantedTag -and $wantedTag -notin $tags) { continue }
        $search = Fold-Text (($row.text, ($tags -join ' ')) -join ' ')
        $matchesAll = $true
        foreach ($word in $words) {
            if (-not $search.Contains($word)) { $matchesAll = $false; break }
        }
        if (-not $matchesAll) { continue }

        $date = $row.utc.Substring(0, 10)
        $stale = $false
        $sources = @()
        if ($row.kind -eq 'claim') {
            $date = $row.checked
            $stale = [string]::CompareOrdinal($date, $cutoff) -lt 0
            $sources = @(foreach ($id in $row.sourceIds) { $byId[$id] })
        } elseif ($byQuestion.ContainsKey($row.id)) { $sources = $byQuestion[$row.id].ToArray() }
        [pscustomobject][ordered]@{
            kind = $row.kind; id = $row.id; date = $date; text = $row.text
            question = $question; sources = $sources; stale = $stale
        }
    }
    if ($null -eq $hits) { 'no prior research' }
    elseif ($Json) { ConvertTo-Json -InputObject @($hits) -Depth 5 -Compress }
    else {
        foreach ($hit in $hits) {
            $mark = if ($hit.stale) { ' STALE' } else { '' }
            "$($hit.kind) $($hit.id) $($hit.date)$mark  $($hit.text)"
            "  question $($hit.question.id) [$($hit.question.status)]  $($hit.question.text)"
            foreach ($source in $hit.sources) {
                $location = if ($source.PSObject.Properties['url']) { $source.url } else { $source.path }
                "  source $($source.id) [$($source.label)] $($source.title)  $location"
            }
        }
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}
