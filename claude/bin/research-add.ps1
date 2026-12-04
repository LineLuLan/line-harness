# Intent: append validated questions, sources and evidence-backed claims to Line's local store.
# Status: local JSONL writer. Next: use research-find.ps1 to retrieve the evidence.
# Blockers: none. Confidence: research-store-selftest.ps1 exercises whole-batch publication.
param(
    [string]$Kind, [string]$Text, [string]$Decision, [string[]]$Tags, [string]$Status,
    [string]$QuestionId, [string]$Url, [string]$Path, [string]$Title, $Published,
    [string]$Label, [string[]]$SourceIds, [string]$Confidence, [string]$Checked,
    [string]$File
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false, $true)

function Confirm-Day($value, $name) {
    $day = [datetime]::MinValue
    if ($value -isnot [string] -or -not [datetime]::TryParseExact($value, 'yyyy-MM-dd',
        [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$day)) {
        throw "$name must be a calendar date in yyyy-MM-dd format."
    }
}

function New-Record($row, $schema, $index, $sha, $priorIds) {
    if ($row -isnot [pscustomobject] -or -not $row.PSObject.Properties['kind'] -or
        $row.kind -isnot [string] -or $row.kind -cnotin @('question','source','claim','status')) {
        throw 'kind must be question, source, claim or status.'
    }
    $kindName = $row.kind
    $type = $schema.$kindName
    $fields = @($type.required | Where-Object { $_ -notin @('id','utc') })
    if ($kindName -eq 'source') {
        $locations = @($type.oneOf | Where-Object { $null -ne $row.PSObject.Properties[$_] })
        if ($locations.Count -ne 1) { throw 'A source requires exactly one of url or path.' }
        $fields += $locations
    }
    foreach ($property in $row.PSObject.Properties) {
        if ($property.Name -notin $fields) { throw "Unexpected $kindName field: $($property.Name)." }
    }
    $record = [ordered]@{}
    foreach ($name in $fields) {
        if (-not $row.PSObject.Properties[$name]) { throw "Missing $kindName field: $name." }
        $value = $row.$name
        if ($name -in @('tags','sourceIds')) {
            if ($value -isnot [array]) { throw "$name must be an array." }
            foreach ($item in $value) {
                if ($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item)) { throw "$name contains an invalid string." }
            }
        } elseif ($name -in @('checked','published')) {
            if ($name -ne 'published' -or $null -ne $value) { Confirm-Day $value $name }
        } elseif ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
            throw "$name must be a nonblank string."
        }
        if ($type.enums.PSObject.Properties[$name] -and $value -cnotin $type.enums.$name) {
            throw "Invalid $name. Expected one of: $($type.enums.$name -join ', ')."
        }
        $record[$name] = $value
    }
    # A batch status can use @N for the generated ID of its Nth input row (1-based).
    if ($kindName -eq 'status' -and $record.questionId -cmatch '^@([1-9][0-9]*)$') {
        $number = 0
        if (-not [int]::TryParse($Matches[1], [ref]$number) -or $number -gt $priorIds.Count) {
            throw 'questionId must identify an existing question.'
        }
        $record.questionId = $priorIds[$number - 1]
    }
    if ($kindName -ne 'question' -and $index[$record.questionId] -ne 'question') {
        throw 'questionId must identify an existing question.'
    }
    if ($kindName -eq 'claim') {
        if ($record.sourceIds.Count -eq 0) { throw 'sourceIds must contain at least one source.' }
        $hasEvidence = $false
        foreach ($id in $record.sourceIds) {
            $labelValue = $index[$id]
            if ($labelValue -notin $schema.source.enums.label) { throw "sourceIds entry '$id' must identify an existing source." }
            if ($labelValue -ne 'located') { $hasEvidence = $true }
        }
        if (-not $hasEvidence) { throw 'A claim cannot use only located sources.' }
    }
    $key = if ($kindName -eq 'source') { $record[$locations[0]] }
        elseif ($kindName -eq 'status') { $record.questionId + $record.status }
        else { $record.text }
    do {
        $record.utc = [datetime]::UtcNow.ToString('o')
        $digest = $sha.ComputeHash($utf8.GetBytes($kindName + $key + $record.utc))
        $record.id = [BitConverter]::ToString($digest, 0, 6).Replace('-','').ToLowerInvariant()
    } while ($index.ContainsKey($record.id))
    return $record
}

try {
    $objects = (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $PSScriptRoot '../ontology/harness.ontology.json'), $utf8))).objects
    $store = $env:RESEARCH_STORE
    if ([string]::IsNullOrWhiteSpace($store)) {
        $store = ($objects.artifacts | Where-Object id -eq 'research').file
    }
    $store = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($store)
    if ($PSBoundParameters.ContainsKey('File')) {
        if ($PSBoundParameters.Count -ne 1) { throw 'Use -File alone for a batch.' }
        $json = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $File).ProviderPath, $utf8)
        if (-not $json.TrimStart().StartsWith('[')) { throw 'Batch input must be a JSON array.' }
        $rows = ConvertFrom-Json -InputObject $json
    } else {
        $named = [hashtable]$PSBoundParameters
        # powershell -File passes "-SourceIds a,b" as one string; split list values on commas.
        foreach ($list in @('Tags','SourceIds')) {
            if ($named.ContainsKey($list)) { $named[$list] = [string[]]@($named[$list] | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() }) }
        }
        $rows = @([pscustomobject]$named)
    }
    if (@($rows).Count -eq 0) { exit 0 }

    $directory = [IO.Path]::GetDirectoryName($store)
    [void][IO.Directory]::CreateDirectory($directory)
    # The lock name survives replacement of the data file. Keep it on disk so all
    # waiters synchronize on the same file, including on first use of the store.
    for ($attempt = 0; ; $attempt++) {
        try {
            $lock = [IO.File]::Open("$store.lock", 'OpenOrCreate', 'ReadWrite', 'None')
            break
        } catch [IO.IOException] {
            if ($attempt -ge 19) { throw }
            Start-Sleep -Milliseconds (10 + 5 * $attempt)
        }
    }
    try {
        $exists = [IO.File]::Exists($store)
        $index = @{}
        if ($exists) {
            foreach ($line in [IO.File]::ReadLines($store, $utf8)) {
                $old = ConvertFrom-Json $line
                $index.Add($old.id, $(if ($old.kind -eq 'source') { $old.label } else { $old.kind }))
            }
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $ids = [Collections.Generic.List[string]]::new()
            $lines = foreach ($row in $rows) {
                $record = New-Record $row $objects.research $index $sha $ids
                $index.Add($record.id, $(if ($record.kind -eq 'source') { $record.label } else { $record.kind }))
                $ids.Add($record.id)
                ConvertTo-Json -InputObject $record -Compress -Depth 5
            }
        } finally { $sha.Dispose() }

        # Stage in the store directory. A reader or a process interruption can
        # observe only the prior snapshot or the complete append.
        $stage = Join-Path $directory ([guid]::NewGuid().ToString('N') + '.tmp')
        try {
            if ($exists) { [IO.File]::Copy($store, $stage) }
            $stream = [IO.File]::Open($stage, 'OpenOrCreate', 'ReadWrite', 'None')
            try {
                if ($stream.Length) {
                    [void]$stream.Seek(-1, 'End')
                    if ($stream.ReadByte() -ne 10) { $stream.WriteByte(10) }
                }
                $bytes = $utf8.GetBytes(($lines -join "`n") + "`n")
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush($true)
            } finally { $stream.Dispose() }
            if ($exists) { [IO.File]::Replace($stage, $store, [NullString]::Value) }
            else { [IO.File]::Move($stage, $store) }
        } finally { if ([IO.File]::Exists($stage)) { [IO.File]::Delete($stage) } }
    } finally { $lock.Dispose() }
    $ids
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}
