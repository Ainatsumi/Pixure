# Pixure per-user setup. This script never installs global prerequisites,
# changes PATH, or changes shortcuts, registry keys, downloads, or app data.
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [ValidateSet('Install','Uninstall','Verify')]
    [string] $Action = 'Install'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$identity = 'Pixure.Windows.Bundle.v1'
$manifestName = 'pixure-manifest.json'
$comparison = [StringComparison]::OrdinalIgnoreCase

function Full-Path([string] $Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or ![IO.Path]::IsPathRooted($Path) -or $Path.StartsWith('\\')) {
        throw "An absolute local path is required: $Path"
    }
    return [IO.Path]::GetFullPath($Path).TrimEnd('\')
}

function Child-Of([string] $Path, [string] $Parent) {
    return $Path.StartsWith($Parent + '\', $comparison)
}

function Overlap([string] $Left, [string] $Right) {
    return $Left.Equals($Right, $comparison) -or (Child-Of $Left $Right) -or (Child-Of $Right $Left)
}

function Assert-PlainDirectory([string] $Path) {
    for ($current = [IO.DirectoryInfo]::new($Path); $null -ne $current; $current = $current.Parent) {
        $item = Get-Item -LiteralPath $current.FullName -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Directory or ancestor is not a normal directory: $($current.FullName)"
        }
    }
}

function Safe-Relative([string] $Name) {
    if ($Name -notmatch '\A[A-Za-z0-9_.+/ -]+\z' -or $Name.StartsWith('/') -or
        $Name.Contains('//') -or $Name.Contains('\')) {
        throw "Invalid package entry: $Name"
    }
    foreach ($part in $Name.Split('/')) {
        if ($part.StartsWith('.') -or $part.EndsWith('.') -or $part.StartsWith(' ') -or $part.EndsWith(' ') -or
            $part -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') {
            throw "Unsafe package entry: $Name"
        }
    }
    return $Name.Replace('/', '\')
}

function Assert-PlainFile([string] $Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Package entry is not a plain file: $Path"
    }
    return $item
}

function Read-Bundle([string] $Root) {
    Assert-PlainDirectory $Root
    $manifestPath = Join-Path $Root $manifestName
    $null = Assert-PlainFile $manifestPath
    if ((Get-Item -LiteralPath $manifestPath).Length -gt 2MB) { throw 'Invalid manifest size.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.format -ne $identity -or $manifest.version -notmatch '\A[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9.+-]*\z') {
        throw "This is not a Pixure installation package: $Root"
    }
    $expected = @{}
    $folders = @{}
    foreach ($entry in $manifest.files.PSObject.Properties) {
        $relative = Safe-Relative $entry.Name
        if ($relative -ieq $manifestName -or $expected.ContainsKey($relative) -or
            [string]$entry.Value -notmatch '\A[0-9a-fA-F]{64}\z') {
            throw "Invalid or repeated manifest entry: $($entry.Name)"
        }
        $expected[$relative] = [string]$entry.Value
        for ($folder = [IO.Path]::GetDirectoryName($relative); $folder; $folder = [IO.Path]::GetDirectoryName($folder)) {
            $folders[$folder] = $true
        }
    }
    foreach ($path in @('pixure.exe','flutter_windows.dll','data\app.so','data\python\pixiv_bridge.py','PixureSetup.ps1')) {
        if (!$expected.ContainsKey($path)) { throw "Required package file missing from manifest: $path" }
    }
    # Enumerate without traversing links; unexpected files/directories can be
    # user-owned and are a refusal, never a reason to delete or overwrite them.
    $todo = [Collections.Generic.Queue[string]]::new()
    $todo.Enqueue($Root)
    $seen = 0
    while ($todo.Count -gt 0) {
        $directory = $todo.Dequeue()
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force) {
            $relative = $item.FullName.Substring($Root.Length + 1)
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing linked package member: $relative"
            }
            if ($item.PSIsContainer) {
                if (!$folders.ContainsKey($relative)) { throw "Unmanaged subdirectory preserved: $relative" }
                $todo.Enqueue($item.FullName)
            } elseif ($relative -ine $manifestName) {
                if (!$expected.ContainsKey($relative)) { throw "Unmanaged file preserved: $relative" }
                if ((Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash -ine $expected[$relative]) {
                    throw "File hash does not match the manifest: $relative"
                }
                $seen++
            }
        }
    }
    if ($seen -ne $expected.Count) { throw 'One or more files in the manifest are missing.' }
    $exe = Assert-PlainFile (Join-Path $Root 'pixure.exe')
    if ($exe.VersionInfo.ProductVersion -ne $manifest.version) {
        throw 'The packaged program version differs from the manifest.'
    }
    return [pscustomobject]@{ Version = $manifest.version; Paths = @($expected.Keys) }
}

function Assert-SetupSibling([string] $Path, [string] $Programs) {
    if (!(Child-Of $Path $Programs) -or [IO.Path]::GetDirectoryName($Path) -ine $Programs -or
        [IO.Path]::GetFileName($Path) -notmatch '\APixure(?:-(install|prior)-[0-9a-f]{32})?\z') {
        throw "Refusing operation outside the Pixure program folder: $Path"
    }
}

function Remove-SetupTree([string] $Path, [string] $Programs) {
    Assert-SetupSibling $Path $Programs
    if (!(Test-Path -LiteralPath $Path)) { return }
    Assert-PlainDirectory $Path
    if (Get-ChildItem -LiteralPath $Path -Force -Recurse -Attributes ReparsePoint | Select-Object -First 1) {
        throw "Linked member in program folder; left untouched: $Path"
    }
    Remove-Item -LiteralPath $Path -Recurse -Force
}

$source = Full-Path $PSScriptRoot
if ($Action -eq 'Verify') {
    $bundle = Read-Bundle $source
    Write-Output "Verified Pixure $($bundle.Version): $($bundle.Paths.Count) files."
    return
}
$local = Full-Path $env:LOCALAPPDATA
Assert-PlainDirectory $local
$programs = Join-Path $local 'Programs'
$target = Join-Path $programs 'Pixure'
Assert-SetupSibling $target $programs
$applicationData = if ($env:IMAGE_ORGANIZER_HOME) { Full-Path $env:IMAGE_ORGANIZER_HOME } else { Join-Path $local 'ImageOrganizer' }
if (Overlap $target $applicationData) {
    throw 'The installation and Pixure data folders overlap. Keep them separate first.'
}
if (Test-Path -LiteralPath $programs) { Assert-PlainDirectory $programs }
$targetExecutable = Join-Path $target 'pixure.exe'
if (Get-Process -Name pixure -ErrorAction SilentlyContinue | Where-Object { $_.Path -ieq $targetExecutable }) {
    throw 'Close the installed Pixure window before installing, upgrading, or uninstalling.'
}
$targetExists = Test-Path -LiteralPath $target
if ($targetExists) {
    $installed = Read-Bundle $target
    $cwd = (Get-Location).Path
    if (Overlap $cwd $target) {
        # A parent working directory is fine; a child inside the program isn't.
        if ($cwd -ieq $target -or (Child-Of $cwd $target)) {
            throw 'Run setup from outside the installed Pixure directory.'
        }
    }
}
if ($Action -eq 'Uninstall') {
    if (!$targetExists) { Write-Output 'Pixure is not installed for this user.'; return }
    if ($PSCmdlet.ShouldProcess($target, 'Remove verified Pixure program files only')) {
        Remove-SetupTree $target $programs
        Write-Output "Uninstalled Pixure $($installed.Version). Data kept at $applicationData"
    }
    return
}
if (Overlap $source $target) { throw 'Extract a new bundle outside the installed Pixure directory before running setup.' }
$bundle = Read-Bundle $source
if (!$PSCmdlet.ShouldProcess($target, "Install Pixure $($bundle.Version)")) { return }
if (!$targetExists -and !(Test-Path -LiteralPath $programs)) {
    New-Item -ItemType Directory -Path $programs | Out-Null
    Assert-PlainDirectory $programs
}
$token = [Guid]::NewGuid().ToString('N')
$stage = Join-Path $programs "Pixure-install-$token"
$previous = Join-Path $programs "Pixure-prior-$token"
Assert-SetupSibling $stage $programs
Assert-SetupSibling $previous $programs
if ((Test-Path -LiteralPath $stage) -or (Test-Path -LiteralPath $previous)) { throw 'Unexpected existing setup directory.' }
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    foreach ($relative in @($bundle.Paths) + @($manifestName)) {
        $from = Join-Path $source $relative
        $to = Join-Path $stage $relative
        $parent = Split-Path -LiteralPath $to
        if (!(Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Copy-Item -LiteralPath $from -Destination $to
    }
    $null = Read-Bundle $stage
    if ($targetExists) { [IO.Directory]::Move($target, $previous) }
    try {
        [IO.Directory]::Move($stage, $target)
    } catch {
        if ($targetExists -and !(Test-Path -LiteralPath $target)) {
            [IO.Directory]::Move($previous, $target)
        }
        throw
    }
    if ($targetExists) {
        $null = Read-Bundle $previous
        Remove-SetupTree $previous $programs
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-SetupTree $stage $programs }
}
Write-Output "Installed Pixure $($bundle.Version): $targetExecutable"
Write-Output "User data was not modified: $applicationData"
