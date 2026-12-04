. (Join-Path $PSScriptRoot 'test-lib.ps1')
. (Join-Path $PSScriptRoot '../bin/sandbox-acl-repair.ps1')

function Get-TestId($Path) {
  $line = & fsutil file queryfileid $Path
  if ($LASTEXITCODE -ne 0 -or "$line" -notmatch '0x[0-9a-f]+') { throw "Cannot read file ID: $Path" }
  $Matches[0]
}
function Get-TestTree($Root) {
  $entries = @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName)
  foreach ($entry in $entries) {
    $hash = if (-not $entry.PSIsContainer) { (Get-FileHash -LiteralPath $entry.FullName).Hash }
    '{0}|{1}' -f $entry.FullName.Substring($Root.Length), $hash
  }
}
function Test-NoStaging($Root) {
  @(Get-ChildItem -LiteralPath $Root -Force -Recurse | Where-Object Name -Match '\.acl(fix|new|old)-').Count -eq 0
}
function New-Case($Name) {
  $path = Join-Path $fixture $Name
  [IO.Directory]::CreateDirectory($path).FullName
}
function Add-TestFile($Root, $Name, $Value = 'content') {
  $path = Join-Path $Root $Name
  [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
  [IO.File]::WriteAllText($path, $Value)
  $path
}

$fixture = New-TestFolder
try {
  $root = New-Case 'worked example'
  $a = Add-TestFile $root 'a.txt' 'A'
  $b = Add-TestFile $root 'sub\b.bin'
  [IO.File]::WriteAllBytes($b, [byte[]](0..255))
  $c = Add-TestFile $root 'sub\deep\c.txt' 'C'
  $head = Add-TestFile $root '.git\HEAD'
  $js = Add-TestFile $root 'node_modules\x.js'
  $modified = [datetime]::Parse('2026-01-02T03:04:05Z').ToUniversalTime()
  [IO.File]::SetLastWriteTimeUtc($a, $modified)
  [IO.File]::SetAttributes($a, [IO.FileAttributes]::ReadOnly)
  $created = [IO.File]::GetCreationTimeUtc($a)
  $owner = (Get-Acl -LiteralPath $a).Owner
  $before = (Get-TestTree $root) -join "`n"
  $items = @($root, $a, $b, $c, $head, $js, (Split-Path $b), (Split-Path $c))
  $ids = @{}
  foreach ($item in $items) { $ids[$item] = Get-TestId $item }
  foreach ($mode in @('dry run', 'timeout', 'no match', 'repair')) {
    $options = @{ Dir = $root; OwnerPattern = $owner }
    switch ($mode) {
      'dry run' { $options.WhatIf = $true }
      'timeout' { $options.MaxSeconds = 0 }
      'no match' { $options.OwnerPattern = 'no-such-test-owner' }
    }
    $result = @(Repair-SandboxOwnedItems @options)
    Assert-True ($result.Count -eq 1) "$mode returns exactly one object"
    $result = $result[0]
    Assert-True (($result.PSObject.Properties.Name -join ',') -ceq 'Files,Dirs,Failed,Skipped,TimedOut,Ms,FailedPaths') "$mode result fields"
    $eligible = $mode -in @('dry run', 'repair')
    Assert-True ($result.Files -eq (3 * [int]$eligible) -and $result.Dirs -eq (2 * [int]$eligible) -and
      $result.Failed -eq 0 -and $result.Skipped -eq 0 -and $result.FailedPaths.Count -eq 0 -and
      $result.TimedOut -eq ($mode -eq 'timeout') -and $result.Ms -ge 0) "$mode counts"
    Assert-True (((Get-TestTree $root) -join "`n") -ceq $before) "$mode preserves every path and byte"
    foreach ($item in $items) {
      $changed = $mode -eq 'repair' -and $item -notin @($root, $head, $js)
      Assert-True (((Get-TestId $item) -ne $ids[$item]) -eq $changed) "$mode identity: $item"
    }
  }
  Assert-True ([IO.File]::GetAttributes($a) -eq [IO.FileAttributes]::ReadOnly -and
    [IO.File]::GetLastWriteTimeUtc($a) -eq $modified -and [IO.File]::GetCreationTimeUtc($a) -eq $created) 'file attributes and UTC timestamps survive'

  foreach ($case in @('locked file', 'locked directory', 'open writer', 'file-verify', 'file-publish', 'dir-publish', 'dir-metadata', 'file-metadata')) {
    $root = New-Case $case
    $isDir = $case -in @('locked directory', 'dir-publish', 'dir-metadata')
    $path = if ($isDir) { [IO.Directory]::CreateDirectory((Join-Path $root 'parent')).FullName } else { $root }
    $first = Add-TestFile $path 'a[1].txt' 'first'
    $second = Add-TestFile $path 'z.txt' 'second'
    $other = Add-TestFile $root 'independent.txt'
    $before = (Get-TestTree $root) -join "`n"
    $failedPath = if ($isDir) { $path } else { $second }
    $failedId = Get-TestId $failedPath
    $secondId = Get-TestId $second
    $firstId = Get-TestId $first
    $otherId = Get-TestId $other
    $injected = @{ Count = 0 }
    $holder = $null
    try {
      if ($case -like 'locked*') {
        $holder = [IO.File]::Open($second, 'Open', 'Read', 'None')
      } elseif ($case -eq 'open writer') {
        $holder = [IO.File]::Open($second, 'Open', 'Write', 'ReadWrite')
      }
      $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -FaultHook {
        param($step, $item, $staging)
        if ($step -eq $case -and $item -eq $failedPath) {
          $injected.Count++
          if ($step -eq 'file-verify') { [IO.File]::WriteAllText($staging, 'corrupted copy') }
          else { throw 'injected failure' }
        }
      }
    } finally { if ($holder) { $holder.Dispose() } }
    if ($case -match '^(file|dir)-') { Assert-True ($injected.Count -eq 1) "$case reached the requested fault" }
    Assert-True ($r.Failed -eq 1 -and $r.FailedPaths -contains $failedPath -and $r.Dirs -eq 0) "$case counts one failure at the original path"
    Assert-True (((Get-TestTree $root) -join "`n") -ceq $before -and (Get-TestId $failedPath) -eq $failedId -and
      (Get-TestId $second) -eq $secondId -and (Test-NoStaging $root)) "$case restores original identity, contents and names"
    Assert-True ((Get-TestId $other) -ne $otherId -and (((Get-TestId $first) -eq $firstId) -eq $isDir)) "$case continues with siblings and preserves rolled-back children"
  }

  foreach ($kind in @('file', 'dir')) {
    $root = New-Case "$kind collision"
    $p = if ($kind -eq 'dir') { [IO.Directory]::CreateDirectory((Join-Path $root 'parent')).FullName } else { Add-TestFile $root 'item' }
    $id = Get-TestId $p
    $collision = @{}
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -FaultHook {
      param($step, $item, $staging)
      if ($step -eq "$kind-stage") {
        $collision.Path = $staging
        if ($kind -eq 'dir') {
          [void][IO.Directory]::CreateDirectory($staging)
          $collision.File = Add-TestFile $staging 'sentinel'
        } else {
          [IO.File]::WriteAllText($staging, 'content')
          $collision.File = $staging
        }
        $collision.Id = Get-TestId $staging
      }
    }
    Assert-True ($r.Failed -eq 1 -and $r.FailedPaths -contains $p -and (Get-TestId $p) -eq $id -and
      (Get-TestId $collision.Path) -eq $collision.Id -and [IO.File]::ReadAllText($collision.File) -ceq 'content') "$kind staging collision leaves both existing entries intact"
  }

  $root = New-Case 'recovery'
  $file = Add-TestFile $root 'completed file'
  $fileId = Get-TestId $file
  $dir = [IO.Directory]::CreateDirectory((Join-Path $root 'completed dir')).FullName
  $dirId = Get-TestId $dir
  1..6 | ForEach-Object { $null = Add-TestFile $root "fail$_" }
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -FaultHook {
    param($step, $item)
    if ($step -like '*-delete' -or ($step -eq 'file-publish' -and $item -like '*\fail?')) { throw 'injected failure' }
  }
  Assert-True ($r.Files -eq 1 -and $r.Dirs -eq 1 -and $r.Failed -eq 8 -and $r.FailedPaths.Count -eq 5 -and
    (Get-TestId $file) -ne $fileId -and (Get-TestId $dir) -ne $dirId) 'final delete faults count completed repairs and cap diagnostics at five'
  $oldIds = @($r.FailedPaths[0..1] | Where-Object { $_ -match '\.aclold-[0-9a-f]{8}$' } | ForEach-Object { Get-TestId $_ })
  Assert-True ($oldIds -contains $fileId -and $oldIds -contains $dirId -and [IO.File]::ReadAllText($file) -ceq 'content') 'both recovery paths lead diagnostics and identify original entries'

  $root = New-Case 'incomplete rollback'
  $p = Add-TestFile $root 'parent\return'
  $q = Add-TestFile $root 'parent\retain'
  $id = Get-TestId $q
  $returnedId = Get-TestId $p
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -FaultHook {
    param($step, $item, $name)
    if ($step -eq 'dir-publish' -or ($step -eq 'dir-move-back' -and $name -eq 'retain')) { throw 'injected failure' }
  }
  $retained = @($r.FailedPaths | Where-Object { $_ -match '\.aclnew-[0-9a-f]{8}$' })
  Assert-True ($r.Failed -eq 1 -and $retained.Count -eq 1 -and (Get-TestId $p) -eq $returnedId -and
    (Get-TestId (Join-Path $retained[0] 'retain')) -eq $id) 'failed child rollback preserves its entry in the reported staging directory'

  $root = New-Case 'owner unavailable'
  $p = Add-TestFile $root 'unknown'
  $other = Add-TestFile $root 'known'
  $id = Get-TestId $p
  $otherId = Get-TestId $other
  $r = & {
    function Get-Acl($LiteralPath) {
      if ($LiteralPath -eq $p) { throw 'cannot read fixture owner' }
      Microsoft.PowerShell.Security\Get-Acl -LiteralPath $LiteralPath
    }
    Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
  }
  Assert-True ($r.Skipped -eq 1 -and $r.Failed -eq 0 -and $r.Files -eq 1 -and
    (Get-TestId $p) -eq $id -and (Get-TestId $other) -ne $otherId) 'unreadable owner leaves its file intact and walk continues'

  $root = New-Case 'mixed owners'
  $protectedChild = Add-TestFile $root 'replace\keep'
  [IO.File]::SetAttributes($protectedChild, 'Hidden, System')
  $matchingChild = Add-TestFile $root 'keep\replace'
  $protectedDir = Split-Path $matchingChild
  $matchingDir = Split-Path $protectedChild
  $attributes = [IO.File]::GetAttributes($protectedChild)
  $acl = (Get-Acl -LiteralPath $protectedChild).Sddl
  $keptId = Get-TestId $protectedChild
  $keptDirId = Get-TestId $protectedDir
  $changedId = Get-TestId $matchingChild
  $changedDirId = Get-TestId $matchingDir
  $r = & {
    function Get-Acl($LiteralPath) {
      if ($LiteralPath -in @($protectedChild, $protectedDir)) { return @{ Owner = 'fixture-other-owner' } }
      Microsoft.PowerShell.Security\Get-Acl -LiteralPath $LiteralPath
    }
    Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
  }
  Assert-True ($r.Dirs -eq 1 -and $r.Files -eq 1 -and $r.Failed -eq 0) "mixed-owner counts: dirs=$($r.Dirs) files=$($r.Files) failed=$($r.Failed)"
  Assert-True ((Get-TestId $protectedChild) -eq $keptId -and (Get-TestId $matchingDir) -ne $changedDirId) 'replaced parent retains the identity of its nonmatching child'
  Assert-True ((Get-Acl -LiteralPath $protectedChild).Sddl -ceq $acl) 'moved hidden system child keeps its ACL'
  Assert-True ([IO.File]::GetAttributes($protectedChild) -eq $attributes -and [IO.File]::ReadAllText($protectedChild) -ceq 'content') 'moved hidden system child keeps contents and attributes'
  Assert-True ((Get-TestId $protectedDir) -eq $keptDirId -and (Get-TestId $matchingChild) -ne $changedId) 'walk enters nonmatching directories to repair matching descendants'

  $root = New-Case 'streams'
  $p = Add-TestFile $root 'file'
  Set-Content -LiteralPath $p -Stream 'extra' -Value 'keep' -NoNewline
  $id = Get-TestId $p
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
  Assert-True ($r.Skipped -eq 1 -and $r.Failed -eq 0 -and $r.Files -eq 0 -and (Get-TestId $p) -eq $id -and
    (Get-Content -LiteralPath $p -Stream 'extra' -Raw) -ceq 'keep' -and [IO.File]::ReadAllText($p) -ceq 'content') 'named stream and default stream survive'

  $root = New-Case 'directory streams'
  $child = Add-TestFile $root 'parent\child'
  $streamDir = Split-Path $child
  # PS 5.1's FileSystem provider does not expose streams on a directory.
  $streamPath = '\\?\' + $streamDir + ':extra'
  [IO.File]::WriteAllText($streamPath, 'directory payload')
  $dirId = Get-TestId $streamDir
  $childId = Get-TestId $child
  foreach ($preview in @($true, $false)) {
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -WhatIf:$preview
    Assert-True ($r.Skipped -eq 1 -and $r.Dirs -eq 0 -and $r.Files -eq 1 -and $r.Failed -eq 0) "directory stream skips only its directory (preview=$preview)"
    Assert-True ((Get-TestId $streamDir) -eq $dirId -and [IO.File]::Exists($streamPath) -and
      [IO.File]::ReadAllText($streamPath) -ceq 'directory payload') "directory stream and identity survive (preview=$preview)"
    Assert-True ((((Get-TestId $child) -eq $childId) -eq $preview) -and [IO.File]::ReadAllText($child) -ceq 'content') "child of directory with a stream remains eligible (preview=$preview)"
  }

  $root = New-Case 'links'
  $p = Add-TestFile $root 'original'
  $aliasPath = Join-Path $root 'alias'
  $outside = Join-Path $fixture 'outside-link'
  New-Item -ItemType HardLink -Path $aliasPath -Value $p | Out-Null
  New-Item -ItemType HardLink -Path $outside -Value $p | Out-Null
  [IO.File]::SetAttributes($p, 'ReadOnly')
  $id = Get-TestId $p
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
  Assert-True ($r.Skipped -eq 1 -and $r.Failed -eq 0 -and $r.Files -eq 0) 'one hard-linked file skipped'
  foreach ($link in @($p, $aliasPath, $outside)) {
    Assert-True ((Get-TestId $link) -eq $id -and [IO.File]::ReadAllText($link) -ceq 'content' -and
      ([IO.File]::GetAttributes($link) -band [IO.FileAttributes]::ReadOnly)) "hard link keeps identity, bytes and ReadOnly: $link"
  }

  $root = New-Case 'hard link in matching parent'
  $p = Add-TestFile $root 'parent\original'
  $parent = Split-Path $p
  $sibling = Add-TestFile $parent 'sibling'
  $siblingId = Get-TestId $sibling
  $outside = Join-Path $fixture 'outside-parent-link'
  New-Item -ItemType HardLink -Path $outside -Value $p | Out-Null
  [IO.File]::SetAttributes($p, 'ReadOnly')
  $id = Get-TestId $p
  $parentId = Get-TestId $parent
  foreach ($preview in @($true, $false)) {
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -WhatIf:$preview
    Assert-True ($r.Failed -eq 0 -and $r.Skipped -eq 1 -and $r.Dirs -eq 1 -and $r.Files -eq 1 -and
      (((Get-TestId $parent) -eq $parentId) -eq $preview) -and (((Get-TestId $sibling) -eq $siblingId) -eq $preview) -and
      (Test-NoStaging $root)) "hard-linked child allows parent and sibling repairs (preview=$preview)"
    Assert-True ((Get-TestId $p) -eq $id -and (Get-TestId $outside) -eq $id -and
      ([IO.File]::GetAttributes($outside) -band [IO.FileAttributes]::ReadOnly) -and
      [IO.File]::ReadAllText($outside) -ceq 'content') "moved hard link preserves shared identity, bytes and ReadOnly (preview=$preview)"
  }

  $root = New-Case 'locked child preview'
  $p = Add-TestFile $root 'parent\locked'
  $id = Get-TestId $p
  $holder = [IO.File]::Open($p, 'Open', 'Read', 'None')
  try { $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -WhatIf } finally { $holder.Dispose() }
  Assert-True ($r.Dirs -eq 1 -and $r.Files -eq 1 -and $r.Failed -eq 0 -and (Get-TestId $p) -eq $id -and
    (Test-NoStaging $root)) 'preview counts an eligible locked child without testing its data lock'

  $root = New-Case 'size'
  $p = Add-TestFile $root 'nonempty'
  $id = Get-TestId $p
  $empty = Add-TestFile $root 'empty' ''
  $emptyId = Get-TestId $empty
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -MaxFileMB 0
  Assert-True ($r.Skipped -eq 1 -and $r.Files -eq 1 -and $r.Failed -eq 0 -and (Get-TestId $p) -eq $id -and
    [IO.File]::ReadAllText($p) -ceq 'content' -and (Get-TestId $empty) -ne $emptyId) 'size limit skips only files strictly above it'

  $root = New-Case 'long path'
  $longName = 'x' * (261 - $root.Length - 1)
  $longPath = [IO.Path]::Combine($root, $longName)
  $extended = '\\?\' + $longPath
  $short = Add-TestFile $root 'short'
  $shortId = Get-TestId $short
  [IO.File]::WriteAllText($extended, 'keep')
  try {
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
    Assert-True ($r.Failed -eq 1 -and $r.FailedPaths -contains $longPath -and $r.Files -eq 1 -and
      [IO.File]::ReadAllText($extended) -ceq 'keep' -and (Get-TestId $short) -ne $shortId) 'overlength entry fails individually and preserves its sibling walk'
  } finally { [IO.File]::Delete($extended) }

  $root = New-Case 'deadline'
  $p = Add-TestFile $root 'first'
  $other = Add-TestFile $root 'second'
  $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -MaxSeconds 1 -FaultHook {
    param($step)
    if ($step -eq 'file-delete') { Start-Sleep -Milliseconds 1100 }
  }
  Assert-True ($r.TimedOut -and $r.Files -eq 1 -and $r.Failed -eq 0 -and $r.Ms -ge 1100 -and
    (Test-NoStaging $root)) 'deadline waits for active cleanup, counts its time and stops before the next item'

  $root = New-Case 'default [owner]'
  $p = Add-TestFile $root 'hidden'
  [IO.File]::SetAttributes($p, 'Hidden, System')
  $id = Get-TestId $p
  $eligible = (Get-Acl -LiteralPath $p).Owner -like '*CodexSandbox*'
  Push-Location -LiteralPath $fixture
  try { $line = Get-DispatchAclRepairLine -Dir 'default [owner]' -Engine codex -Sandbox workspace-write }
  finally { Pop-Location }
  Assert-True ($line -match "^acl-repair: files=$([int]$eligible) dirs=0 failed=0 skipped=0 ms=\d+$" -and
    (((Get-TestId $p) -ne $id) -eq $eligible) -and [IO.File]::ReadAllText($p) -ceq 'content' -and
    [IO.File]::GetAttributes($p) -eq [IO.FileAttributes]'Hidden, System') 'default dispatch repair uses the real owner and resolves a literal relative Dir'

  $root = New-Case 'exclusions'
  $parent = Join-Path $root 'parent'
  $p = Add-TestFile $parent 'NoDe_MoDuLeS\x.js'
  $inside = Split-Path $p
  $parentId = Get-TestId $parent
  $insideId = Get-TestId $inside
  $id = Get-TestId $p
  $target = New-Case 'junction target'
  $outside = Add-TestFile $target 'sentinel'
  $targetId = Get-TestId $outside
  $nested = Add-TestFile $target 'nested\file'
  $nestedId = Get-TestId $nested
  $junction = Join-Path $parent 'junction'
  New-Item -ItemType Junction -Path $junction -Value $target | Out-Null
  try {
    $junctionId = Get-TestId $junction
    $targetDirId = Get-TestId $target
    Assert-True ($junctionId -ne $targetDirId) 'file ID query distinguishes the junction entry from the target directory'
    $r = Repair-SandboxOwnedItems -Dir $junction -OwnerPattern $owner
    Assert-True ($r.Skipped -eq 1 -and $r.Dirs -eq 0 -and $r.Files -eq 0) 'reparse root refused'
    $r = Repair-SandboxOwnedItems -Dir (Join-Path $junction 'nested') -OwnerPattern $owner
    Assert-True ($r.Files -eq 0 -and (Get-TestId $nested) -eq $nestedId) 'root below a junction leaves the target subtree intact'
    $r = Repair-SandboxOwnedItems -Dir $inside -OwnerPattern $owner
    Assert-True ($r.Files -eq 0 -and (Get-TestId $p) -eq $id) 'excluded root leaves its contents intact'
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner
    Assert-True ($r.Dirs -eq 1 -and $r.Files -eq 0 -and $r.Failed -eq 0 -and (Get-TestId $parent) -ne $parentId -and
      (Get-TestId $inside) -eq $insideId -and (Get-TestId $p) -eq $id -and [IO.File]::ReadAllText($p) -ceq 'content') 'excluded child keeps identity and contents when its parent is replaced'
    Assert-True ((Get-TestId $junction) -eq $junctionId -and (Get-TestId $target) -eq $targetDirId -and
      ((Get-Item -LiteralPath $junction -Force).Target -eq $target) -and (Get-TestId $outside) -eq $targetId -and
      [IO.File]::ReadAllText((Join-Path $junction 'sentinel')) -ceq 'content') 'junction still references the unchanged external file'
  } finally { [IO.Directory]::Delete($junction) }

  # Both views refer to the same fixture file. Preview counts distinguish a
  # stale traversal without performing any repair through the changed path.
  $root = New-Case 'queued preview'
  $branch = Join-Path $root 'branch'
  $queued = Add-TestFile $branch 'inner\child'
  $queuedId = Get-TestId $queued
  $savedBranch = Join-Path (New-Case 'saved preview tree') 'branch'
  $swap = @{ Linked = $false }
  try {
    $r = Repair-SandboxOwnedItems -Dir $root -OwnerPattern $owner -WhatIf -FaultHook {
      param($step, $item)
      if ($step -eq 'before-item' -and $item -eq $queued) {
        [IO.Directory]::Move($branch, $savedBranch)
        New-Item -ItemType Junction -Path $branch -Value $savedBranch | Out-Null
        $swap.Linked = $true
      }
    }
    Assert-True ($swap.Linked -and $r.Skipped -eq 1 -and $r.Files -eq 0 -and $r.Dirs -eq 2 -and
      $r.Failed -eq 0) 'queued child is skipped when its grandparent becomes a junction'
    $savedChild = Join-Path $savedBranch 'inner\child'
    Assert-True ($swap.Linked -and (Get-TestId $savedChild) -eq $queuedId -and
      [IO.File]::ReadAllText($savedChild) -ceq 'content') 'queued preview retains target file identity and bytes'
  } finally { if ($swap.Linked) { [IO.Directory]::Delete($branch) } }

  $root = New-Case 'guard'
  $prefix = $root + '\'
  $fileAncestor = Add-TestFile $root 'plain-file'
  $adjacent = New-Case 'guard-other'
  foreach ($candidate in @((Join-Path $root 'missing\child'), (Join-Path $fileAncestor 'child'), (Join-Path $adjacent 'child'))) {
    $held = [Collections.Generic.List[Microsoft.Win32.SafeHandles.SafeFileHandle]]::new()
    try {
      Assert-True (-not [SandboxAclRepair.Native]::HoldAncestors($root, $prefix, $candidate, $held)) "ancestor validation rejects $candidate"
    } finally { foreach ($handle in $held) { $handle.Dispose() } }
  }

  foreach ($gate in @('grok', 'read-only', 'opt out', 'all three', 'writable', 'timeout', 'error')) {
    $probe = @{ Calls = 0; Dir = '' }
    $argsForLine = @{
      Dir = $root
      Engine = if ($gate -in @('grok', 'all three')) { 'grok' } else { 'codex' }
      Sandbox = if ($gate -in @('read-only', 'all three')) { 'read-only' } else { 'workspace-write' }
      NoAclRepair = $gate -in @('opt out', 'all three')
      Repair = {
        param($Dir)
        $probe.Calls++; $probe.Dir = $Dir
        if ($gate -eq 'error') { throw "first`r`nsecond" }
        @{ Files = 2; Dirs = 3; Failed = 4; Skipped = 5; Ms = 6; TimedOut = $gate -eq 'timeout' }
      }
    }
    $line = Get-DispatchAclRepairLine @argsForLine
    $expected = 'acl-repair: files=2 dirs=3 failed=4 skipped=5 ms=6'
    switch ($gate) {
      'timeout' { $expected += ' timed-out' }
      'error' { $expected = 'acl-repair: error first second' }
      'writable' {}
      default { $expected = $null }
    }
    Assert-True ($line -ceq $expected -and $probe.Calls -eq [int]($null -ne $expected) -and
      ($probe.Calls -eq 0 -or $probe.Dir -ceq $root)) "dispatch gate: $gate"
  }
} finally { Remove-TestFolder $fixture }
Complete-Tests
