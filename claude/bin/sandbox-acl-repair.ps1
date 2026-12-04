# Recreate sandbox-owned entries while the dispatcher holds the workspace lock.
# KNOWN LIMITS: An ADMIN-owned child moved with its parent keeps its own ACL. A competing edit
# between verification and rename is not detected. Paths over 260 characters
# fail the item and count in Failed. Moving a hard-linked file can set the Archive bit shared by its links.
# WhatIf counts eligibility only; a locked child can still make the real repair fail.

function Initialize-SandboxRepairNative {
  if ('SandboxAclRepair.Native' -as [type]) { return }
  Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace SandboxAclRepair {
    public static class Native {
        [StructLayout(LayoutKind.Sequential)]
        public struct FileInfo {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Creation, Access, Write;
            public uint Volume, SizeHigh, SizeLow, NumberOfLinks, IndexHigh, IndexLow;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInfo info);

        public static FileInfo Inspect(SafeFileHandle file) {
            FileInfo info;
            if (!GetFileInformationByHandle(file, out info))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return info;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string path, uint access, uint share,
            IntPtr security, uint disposition, uint flags, IntPtr template);

        public static FileInfo InspectEntry(string path) {
            // Metadata only, share all, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT.
            using (var file = CreateFileW(path, 0, 7, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero)) {
                if (file.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
                return Inspect(file);
            }
        }

        public static bool HoldAncestors(string root, string rootPrefix, string path, List<SafeFileHandle> held) {
            string full = Path.GetFullPath(path);
            if (full.Length <= rootPrefix.Length || !String.Equals(full, path, StringComparison.OrdinalIgnoreCase) ||
                !full.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase)) return false;

            // Check from the root outwards. Keep each directory open without
            // delete sharing until this item's repair and enumeration finish.
            string ancestor = root;
            int start = rootPrefix.Length;
            while (true) {
                const uint flags = 0x02000000 | 0x00200000; // BACKUP_SEMANTICS | OPEN_REPARSE_POINT
                var handle = CreateFileW(ancestor, 1, (uint)FileShare.ReadWrite, IntPtr.Zero, 3, flags, IntPtr.Zero);
                held.Add(handle);
                if (handle.IsInvalid) return false;
                FileAttributes attrs = (FileAttributes)Inspect(handle).Attributes;
                if ((attrs & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
                    return false;
                int separator = full.IndexOf(Path.DirectorySeparatorChar, start);
                if (separator < 0) return true;
                ancestor = full.Substring(0, separator);
                start = separator + 1;
            }
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct StreamData {
            public long Size;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 296)] public string Name;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr FindFirstStreamW(string path, int level, out StreamData data, uint flags);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool FindClose(IntPtr handle);

        public static bool DirectoryHasStreams(string path) {
            StreamData data;
            IntPtr handle = FindFirstStreamW(path, 0, out data, 0);
            if (handle == new IntPtr(-1)) {
                int error = Marshal.GetLastWin32Error();
                if (error == 38) return false; // ERROR_HANDLE_EOF: no data streams.
                throw new Win32Exception(error);
            }
            if (!FindClose(handle)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return true; // Directories have no unnamed data stream.
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateDirectoryW(string path, IntPtr securityAttributes);

        // Directory.CreateDirectory also succeeds when the destination already exists.
        public static void CreateNewDirectory(string path) {
            if (!CreateDirectoryW(path, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }
}
'@
}

function Add-SandboxRepairPath($List, [string]$Path) {
  if ($List.Count -lt 5 -and -not $List.Contains($Path)) { $List.Add($Path) }
}

function Move-SandboxRepairEntry([string]$Source, [string]$Destination, [bool]$Directory) {
  if ($Directory) { [IO.Directory]::Move($Source, $Destination) }
  else { [IO.File]::Move($Source, $Destination) }
}

function Restore-SandboxMoveArchive($Path, $OriginalAttributes) {
  # Restore Archive on singly linked files. Hard links share their attributes.
  if ($OriginalAttributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::Archive)) { return }
  $attrs = [IO.File]::GetAttributes($Path)
  if ($attrs -band [IO.FileAttributes]::Archive) {
    if ([SandboxAclRepair.Native]::InspectEntry($Path).NumberOfLinks -gt 1) { return }
    [IO.File]::SetAttributes($Path, $attrs -band (-bnot [IO.FileAttributes]::Archive))
  }
}

function Set-SandboxRepairMetadata($Path, $Created, $Written, $Attributes) {
  $type = if ($Attributes -band [IO.FileAttributes]::Directory) { [IO.Directory] } else { [IO.File] }
  $type::SetCreationTimeUtc($Path, $Created)
  $type::SetLastWriteTimeUtc($Path, $Written)
  [IO.File]::SetAttributes($Path, $Attributes)
  if ([IO.File]::GetAttributes($Path) -ne $Attributes) { throw 'Could not restore all attributes' }
}

function Remove-SandboxRepairEntry($Path, [bool]$Directory) {
  $attrs = [IO.File]::GetAttributes($Path)
  if ($attrs -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected reparse point during cleanup' }
  if ($attrs -band [IO.FileAttributes]::ReadOnly) {
    if (-not $Directory) {
      $reader = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
      try {
        if ([SandboxAclRepair.Native]::Inspect($reader.SafeFileHandle).NumberOfLinks -gt 1) {
          throw 'A second hard link prevents clearing ReadOnly'
        }
        [IO.File]::SetAttributes($Path, $attrs -band (-bnot [IO.FileAttributes]::ReadOnly))
      } finally { $reader.Dispose() }
    } else { [IO.File]::SetAttributes($Path, $attrs -band (-bnot [IO.FileAttributes]::ReadOnly)) }
  }
  if ($Directory) { [IO.Directory]::Delete($Path) } else { [IO.File]::Delete($Path) }
}

# True permits the walk to enter a directory, including a skipped stream-bearing
# directory. False leaves a failed directory's rolled-back subtree alone.
function Invoke-SandboxOwnedItemRepair {
  param($Path, $Attributes, $State, $MaxFileMB, [bool]$Preview, $FaultHook)
  $directory = [bool]($Attributes -band [IO.FileAttributes]::Directory)
  $kind = if ($directory) { 'dir' } else { 'file' }
  $suffix = [guid]::NewGuid().ToString('N').Substring(0, 8)
  $stage = if ($directory) { "$Path.aclnew-$suffix" } else { "$Path.aclfix-$suffix" }
  $old = "$Path.aclold-$suffix"
  $stageCreated = $false
  $oldRenamed = $false
  $published = $false
  $moved = $null
  try {
    Initialize-SandboxRepairNative
    if ($directory -and [SandboxAclRepair.Native]::DirectoryHasStreams($Path)) {
      $State.Result.Skipped++
      return $true
    }
    $created = [IO.File]::GetCreationTimeUtc($Path)
    $written = [IO.File]::GetLastWriteTimeUtc($Path)
    if (-not $directory) {
      # Keep writers out from the first hash through the competing-edit check.
      $reader = $null
      try {
        if ($Preview) {
          $info = [SandboxAclRepair.Native]::InspectEntry($Path)
          $length = [IO.FileInfo]::new($Path).Length
        } else {
          $reader = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
          $info = [SandboxAclRepair.Native]::Inspect($reader.SafeFileHandle)
          $length = $reader.Length
        }
        if ($info.NumberOfLinks -gt 1) {
          $key = '{0}/{1}/{2}' -f $info.Volume, $info.IndexHigh, $info.IndexLow
          if ($State.HardLinks.Add($key)) { $State.Result.Skipped++ }
          return $false
        }
        $named = @(Get-Item -LiteralPath $Path -Force -Stream * -ErrorAction Stop | Where-Object Stream -ne ':$DATA')
        if ($named.Count -or $length -gt ([long]$MaxFileMB * 1MB)) {
          $State.Result.Skipped++
          return $false
        }
        if ($stage.Length -gt 260) { throw 'Staging path exceeds 260 characters' }
        if (-not $Preview) {
          $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path -ErrorAction Stop).Hash
          if (-not $hash) { throw 'Cannot hash source file' }
          if ($FaultHook) { $null = & $FaultHook 'file-stage' $Path $stage }
          $writer = [IO.File]::Open($stage, 'CreateNew', 'Write', 'None')
          $stageCreated = $true
          try { $reader.CopyTo($writer) } finally { $writer.Dispose() }
          if ($FaultHook) { $null = & $FaultHook 'file-verify' $Path $stage }
          if ((Get-FileHash -Algorithm SHA256 -LiteralPath $stage -ErrorAction Stop).Hash -cne $hash -or
              [IO.FileInfo]::new($Path).Length -ne $length -or [IO.File]::GetLastWriteTimeUtc($Path) -ne $written) {
            throw 'File changed during copy'
          }
        }
      } finally { if ($reader) { $reader.Dispose() } }
    }
    if ($directory) {
      if ($stage.Length -gt 260) { throw 'Staging path exceeds 260 characters' }
      if (-not $Preview) {
        if ($FaultHook) { $null = & $FaultHook 'dir-stage' $Path $stage }
        [SandboxAclRepair.Native]::CreateNewDirectory($stage)
        $stageCreated = $true
        $moved = [Collections.Generic.List[IO.FileSystemInfo]]::new()
      }
      foreach ($child in [IO.DirectoryInfo]::new($Path).GetFileSystemInfos()) {
        $dest = [IO.Path]::Combine($stage, $child.Name)
        if ($dest.Length -gt 260) { throw 'Child staging path exceeds 260 characters' }
        if (-not $Preview) {
          Move-SandboxRepairEntry $child.FullName $dest ($child -is [IO.DirectoryInfo])
          $moved.Add($child)
          Restore-SandboxMoveArchive $dest $child.Attributes
        }
      }
    }
    if ($Preview) {
      if ($directory) { $State.Result.Dirs++ } else { $State.Result.Files++ }
      return $true
    }
    Move-SandboxRepairEntry $Path $old $directory
    $oldRenamed = $true
    if ($FaultHook) { $null = & $FaultHook "$kind-publish" $Path $stage }
    Move-SandboxRepairEntry $stage $Path $directory
    $published = $true
    if ($FaultHook) { $null = & $FaultHook "$kind-metadata" $Path }
    Set-SandboxRepairMetadata $Path $created $written $Attributes
  } catch {
    $State.Result.Failed++
    if ($published) {
      try {
        Move-SandboxRepairEntry $Path $stage $directory
        $published = $false
      } catch { Add-SandboxRepairPath $State.StagePaths $Path }
    }
    if ($oldRenamed -and -not $published) {
      try {
        Move-SandboxRepairEntry $old $Path $directory
        $oldRenamed = $false
        Restore-SandboxMoveArchive $Path $Attributes
      } catch {
        if ($oldRenamed) { Add-SandboxRepairPath $State.OldPaths $old }
      }
    } elseif ($oldRenamed) { Add-SandboxRepairPath $State.OldPaths $old }
    if ($stageCreated) {
      $source = if ($published) { $Path } else { $stage }
      $original = if ($oldRenamed) { $old } else { $Path }
      foreach ($child in $moved) {
        try {
          if ($FaultHook) { $null = & $FaultHook 'dir-move-back' $Path $child.Name }
          $restoredPath = [IO.Path]::Combine($original, $child.Name)
          Move-SandboxRepairEntry ([IO.Path]::Combine($source, $child.Name)) $restoredPath ($child -is [IO.DirectoryInfo])
        } catch { continue } # The child remains in source; nonrecursive cleanup reports it below.
        try { Restore-SandboxMoveArchive $restoredPath $child.Attributes } catch { Add-SandboxRepairPath $State.Paths $restoredPath }
      }
      if (-not $published) {
        # Nonrecursive delete preserves any child that could not be moved back.
        try { Remove-SandboxRepairEntry $stage $directory } catch { Add-SandboxRepairPath $State.StagePaths $stage }
      }
      if ($directory -and $moved.Count) {
        try { Set-SandboxRepairMetadata $original $created $written $Attributes } catch { Add-SandboxRepairPath $State.Paths $original }
      }
    }
    Add-SandboxRepairPath $State.Paths $Path
    return $false
  }

  if ($directory) { $State.Result.Dirs++ } else { $State.Result.Files++ }
  try {
    if ($FaultHook) { $null = & $FaultHook "$kind-delete" $Path $old }
    Remove-SandboxRepairEntry $old $directory
  } catch {
    $State.Result.Failed++
    Add-SandboxRepairPath $State.OldPaths $old
  }
  return $true
}

function Repair-SandboxOwnedItems {
  param(
    [Parameter(Mandatory=$true)][string]$Dir,
    [string]$OwnerPattern = '*CodexSandbox*',
    [ValidateRange(0, 2147483647)][int]$MaxSeconds = 60,
    [ValidateRange(0, 2147483647)][int]$MaxFileMB = 256,
    [switch]$WhatIf,
    [scriptblock]$FaultHook
  )
  $ErrorActionPreference = 'Stop'
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $result = [pscustomobject][ordered]@{ Files = 0; Dirs = 0; Failed = 0; Skipped = 0; TimedOut = $false; Ms = 0L; FailedPaths = @() }
  $state = @{
    Result = $result
    HardLinks = New-Object 'Collections.Generic.HashSet[string]'
    OldPaths = New-Object 'Collections.Generic.List[string]'
    StagePaths = New-Object 'Collections.Generic.List[string]'
    Paths = New-Object 'Collections.Generic.List[string]'
  }
  $rootInfo = [IO.DirectoryInfo]::new($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Dir))
  $root = $rootInfo.FullName
  if ($root.Length -gt $rootInfo.Root.FullName.Length) { $root = $root.TrimEnd('\') }
  $rootPrefix = $root.TrimEnd('\') + '\'
  $pending = New-Object 'Collections.Generic.Stack[string]'
  $pending.Push($root)
  # A root supplied through a junction or inside an excluded tree has the same
  # boundary as a junction or exclusion encountered during the walk.
  $ancestors = New-Object 'Collections.Generic.Stack[IO.DirectoryInfo]'
  for ($parent = $rootInfo; $parent; $parent = $parent.Parent) { $ancestors.Push($parent) }
  while ($ancestors.Count -and $MaxSeconds -gt 0) {
    $parent = $ancestors.Pop()
    if ($parent.Name -in @('.git', 'node_modules') -or
        ([IO.File]::GetAttributes($parent.FullName) -band [IO.FileAttributes]::ReparsePoint)) {
      $result.Skipped++
      $pending.Clear()
      break
    }
  }
  while ($pending.Count) {
    if ($timer.Elapsed.TotalSeconds -ge $MaxSeconds) { $result.TimedOut = $true; break }
    $path = $pending.Pop()
    $failuresBefore = $result.Failed
    $held = [Collections.Generic.List[Microsoft.Win32.SafeHandles.SafeFileHandle]]::new()
    try {
      if ($path -ne $root -and $FaultHook) { $null = & $FaultHook 'before-item' $path }
      if ($path.Length -gt 260) { throw 'Path exceeds 260 characters' }
      if ($path -ne $root) {
        Initialize-SandboxRepairNative
        try { $safe = [SandboxAclRepair.Native]::HoldAncestors($root, $rootPrefix, $path, $held) } catch { $safe = $false }
        if (-not $safe) { $result.Skipped++; continue }
      }
      $attrs = [IO.File]::GetAttributes($path)
      if ($attrs -band [IO.FileAttributes]::ReparsePoint) { $result.Skipped++; continue }
      if ($path -ne $root) {
        $owner = try { (Get-Acl -LiteralPath $path -ErrorAction Stop).Owner } catch { $null }
        if (-not $owner) { $result.Skipped++ }
        elseif ($owner -like $OwnerPattern) {
          if (-not (Invoke-SandboxOwnedItemRepair $path $attrs $state $MaxFileMB $WhatIf.IsPresent $FaultHook)) { continue }
        }
      }
      if ($attrs -band [IO.FileAttributes]::Directory) {
        # Snapshot after publication. Recovery names created later in this level
        # cannot be mistaken for additional work in the same pass.
        foreach ($child in [IO.Directory]::GetFileSystemEntries($path)) {
          if ([IO.Path]::GetFileName($child) -notin @('.git', 'node_modules')) { $pending.Push($child) }
        }
      }
    } catch {
      if ($result.Failed -eq $failuresBefore) { $result.Failed++ }
      Add-SandboxRepairPath $state.Paths $path
    } finally { foreach ($handle in $held) { $handle.Dispose() } }
  }
  $paths = $state.OldPaths.ToArray() + $state.StagePaths.ToArray() + $state.Paths.ToArray()
  $result.FailedPaths = @($paths | Select-Object -Unique -First 5)
  $result.Ms = $timer.ElapsedMilliseconds
  return $result
}

function Get-DispatchAclRepairLine {
  param([string]$Dir, [string]$Engine, [string]$Sandbox, [switch]$NoAclRepair,
    [scriptblock]$Repair = { param($Dir) Repair-SandboxOwnedItems -Dir $Dir })
  if ($Engine -eq 'grok' -or $Sandbox -eq 'read-only' -or $NoAclRepair) { return $null }
  try {
    $r = & $Repair -Dir $Dir
    $line = 'acl-repair: files={0} dirs={1} failed={2} skipped={3} ms={4}' -f $r.Files, $r.Dirs, $r.Failed, $r.Skipped, $r.Ms
    if ($r.TimedOut) { $line += ' timed-out' }
    return $line
  } catch { return ('acl-repair: error ' + ($_.Exception.Message -replace '[\r\n]+', ' ')) }
}
