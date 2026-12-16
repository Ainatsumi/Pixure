# Exercise the downloaded bundle lifecycle under a disposable Windows user folder.
[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string] $BeforeBundle,
  [Parameter(Mandatory)] [string] $AfterBundle,
  [Parameter(Mandatory)] [string] $ProbeRoot,
  [Parameter(Mandatory)] [string] $Python,
  [switch] $RequireBundledAfter
)
$ErrorActionPreference='Stop'
$BeforeBundle=(Resolve-Path -LiteralPath $BeforeBundle).Path
$AfterBundle=(Resolve-Path -LiteralPath $AfterBundle).Path
$probe=[IO.Path]::GetFullPath($ProbeRoot)
if (Test-Path -LiteralPath $probe) { throw 'Use a new test directory.' }
New-Item -ItemType Directory -Path $probe | Out-Null
$profiles=Join-Path $probe 'profiles'
New-Item -ItemType Directory -Path $profiles | Out-Null
$names=@('PATH','LOCALAPPDATA','IMAGE_ORGANIZER_HOME')
$old=@{}
foreach($name in $names){$old[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
$beforeVersion=(Get-Item -LiteralPath (Join-Path $BeforeBundle 'pixure.exe')).VersionInfo.ProductVersion
$afterVersion=(Get-Item -LiteralPath (Join-Path $AfterBundle 'pixure.exe')).VersionInfo.ProductVersion
if ($beforeVersion -eq $afterVersion) {throw 'Provide two distinct builds for upgrade'}
$shell=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
function Invoke-Setup([string] $Script, [string] $Action, [bool] $ShouldSucceed=$true) {
  & $shell -NoLogo -NoProfile -NonInteractive -File $Script -Action $Action
  if (($LASTEXITCODE -eq 0) -ne $ShouldSucceed) {
    throw "Unexpected setup result for $Action from $Script ($LASTEXITCODE)."
  }
}
try {
  $env:PATH=(Join-Path $env:WINDIR 'System32')+';'+$env:WINDIR
  $env:LOCALAPPDATA=$profiles
  $env:IMAGE_ORGANIZER_HOME=Join-Path $profiles 'ImageOrganizer'
  $install=Join-Path $profiles 'Programs\Pixure'
  $installedExe=Join-Path $install 'pixure.exe'
  $beforeSetup=Join-Path $BeforeBundle 'PixureSetup.ps1'
  $afterSetup=Join-Path $AfterBundle 'PixureSetup.ps1'
  $installedSetup=Join-Path $install 'PixureSetup.ps1'
  $paths=@(
    (Join-Path $env:IMAGE_ORGANIZER_HOME 'pixure_flutter\history.json'),
    (Join-Path $env:IMAGE_ORGANIZER_HOME 'pixure_flutter\search.json'),
    (Join-Path $env:IMAGE_ORGANIZER_HOME 'pixure_flutter\downloads.json'),
    (Join-Path $env:IMAGE_ORGANIZER_HOME 'pixiv-edge\fixture.txt'),
    (Join-Path $probe 'source-library\fixture.png'),
    (Join-Path $probe 'custom-downloads\fixture.jpg')
  )
  $hashes=@{}
  foreach($path in $paths){
    New-Item -ItemType Directory -Path (Split-Path -LiteralPath $path) -Force | Out-Null
    [IO.File]::WriteAllText($path,'Isolated Pixure lifecycle sentinel: '+$path)
    $hashes[$path]=(Get-FileHash -LiteralPath $path).Hash
  }
  function Same-User-Files {
    foreach($path in $paths){
      if ((Get-FileHash -LiteralPath $path).Hash -ne $hashes[$path]) {
        throw "User file changed: $path"
      }
    }
  }

  Invoke-Setup $beforeSetup 'Install'
  if ((Get-Item -LiteralPath $installedExe).VersionInfo.ProductVersion -ne $beforeVersion) {throw 'First installation version'}
  & $Python -X utf8 -B (Join-Path $PSScriptRoot 'smoke_windows.py') --app $installedExe --version $beforeVersion --python $Python --profile (Join-Path $probe 'startup-before')
  if ($LASTEXITCODE -ne 0){throw 'Old build startup failed'}
  Same-User-Files

  Invoke-Setup $afterSetup 'Install'
  Invoke-Setup $installedSetup 'Verify'
  if ((Get-Item -LiteralPath $installedExe).VersionInfo.ProductVersion -ne $afterVersion) {throw 'Upgraded installation version'}
  $extra = @()
  if (!$RequireBundledAfter) { $extra = @('--python',$Python) }
  & $Python -X utf8 -B (Join-Path $PSScriptRoot 'smoke_windows.py') --app $installedExe --version $afterVersion --profile (Join-Path $probe 'startup-after') @extra
  if ($LASTEXITCODE -ne 0){throw 'New build startup failed'}
  Same-User-Files

  $foreign=Join-Path $install 'personal-note.txt'
  [IO.File]::WriteAllText($foreign,'Keep files unknown to the installer.')
  Invoke-Setup $installedSetup 'Uninstall' $false
  if ((Get-Content -LiteralPath $foreign -Raw) -ne 'Keep files unknown to the installer.') {throw 'Unknown file changed'}
  Invoke-Setup $afterSetup 'Install' $false
  if ((Get-Item -LiteralPath $installedExe).VersionInfo.ProductVersion -ne $afterVersion) {throw 'Refused upgrade altered installed version'}
  Remove-Item -LiteralPath $foreign
  Invoke-Setup $installedSetup 'Uninstall'
  if (Test-Path -LiteralPath $install) {throw 'Uninstall left the installed folder'}
  Same-User-Files
  Write-Output 'Install, startup, upgrade, second startup, unknown-file refusal, uninstall, and all six user data hashes verified.'
} finally {
  foreach($name in $names){[Environment]::SetEnvironmentVariable($name,$old[$name],'Process')}
}
