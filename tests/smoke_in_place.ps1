# Run only selected functions from the staged installer and mock all Windows
# integration. No registry writes, shortcuts or real player processes.
param([string]$Stage, [string]$Work)
$ErrorActionPreference = 'Stop'

function Read-Installer([string]$Name) {
    $path = Join-Path $Stage "installer\windows\$Name.ps1"
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
    return $ast
}

$install = Read-Installer 'install'
$uninstall = Read-Installer 'uninstall'
[void](Read-Installer 'umpv-register')
[void](Read-Installer 'umpv-unregister')
$root = Join-Path $Work 'portable [test] & media'
$dir = Join-Path $root 'installer\windows'
[void][IO.Directory]::CreateDirectory($dir)
[void][IO.Directory]::CreateDirectory((Join-Path $root 'portable_config\playkit'))
Copy-Item -LiteralPath (Join-Path $Stage 'portable_config\playkit\installer.json') -Destination (Join-Path $root 'portable_config\playkit')
[IO.File]::WriteAllText((Join-Path $root 'mpv.exe'), 'fixture')
$languageScript = Join-Path $Stage 'installer\windows\language.ps1'
Copy-Item -LiteralPath $languageScript -Destination $dir
. $languageScript

# Validate the packaged resources, without writing to the packaged user layer.
$testPreference = Join-Path $Work 'language.txt'
$columns = @('en', 'zh-Hans', 'zh-Hant', 'ja')
for ($i = 0; $i -lt $columns.Count; $i++) {
    [IO.File]::WriteAllText($testPreference, $columns[$i])
    if ((Resolve-PlayKitLanguage $testPreference) -ne $columns[$i]) {
        throw "Installer language preference mismatch ($i)"
    }
    $script:PlayKitColumn = $i
    if (((Get-PlayKitText 'remove_title') + '.lnk') -ne $script:UninstallLinks[$i]) {
        throw "Installer shortcut mismatch ($i)"
    }
    if (-not (Get-PlayKitText 'missing_mpv' $root).Contains($root)) {
        throw "Installer path argument lost ($i)"
    }
}
if ($script:InstallerFallback.title -ne 'mpv PlayKit Setup') { throw 'Missing English installer resources' }

# Run the real path initialization and install logic from a different cwd.
$body = $install.Extent.Text
$firstFunction = $body.IndexOf('function Write-Log')
if ($firstFunction -lt 0 -or $body.Contains('FolderBrowserDialog')) { throw 'Unexpected installer UI' }
$probe = $body.Substring(0, $firstFunction)
foreach ($node in $install.EndBlock.Statements) {
    if ($node.Name -in @('Assert-PlayKitPackage', 'Install-PlayKit', 'Get-MediaExtensions', 'Get-PackageVersion', 'Get-RepositoryUrl')) {
        $probe += $node.Extent.Text + [Environment]::NewLine
    }
}
$probe += @'
function Write-Log {}
function Copy-Package { throw 'Unexpected copy' }
function Invoke-Updater { throw 'Unexpected repair' }
function Register-Integration {
    param($Target, $ExePath)
    if ($Target -ne $script:PackageRoot -or $ExePath -ne (Join-Path $Target 'mpv.exe')) {
        throw 'Incorrect registration target'
    }
    return $Target
}
Install-PlayKit -Source $script:PackageRoot -Target $InstallDir
'@
$testScript = Join-Path $dir 'probe.ps1'
[IO.File]::WriteAllText($testScript, $probe, [Text.Encoding]::UTF8)
foreach ($switches in @(@{GuiWorker=$true}, @{Silent=$true}, @{Silent=$true; InstallDir="$root\"})) {
    $result = & $testScript @switches
    # The runner can pass an 8.3 TEMP path while PowerShell expands the
    # script directory. Verify the actual file, not the spelling of TEMP.
    if (-not $result -or [IO.File]::ReadAllText((Join-Path $result 'mpv.exe')) -ne 'fixture') {
        throw "Expected in-place registration at [$root], got [$result]"
    }
}

foreach ($node in $uninstall.EndBlock.Statements) {
    if ($node.Name -in @('Test-CopyInstall', 'Uninstall-PlayKit')) {
        . ([scriptblock]::Create($node.Extent.Text))
    }
}
$script:InstallDir = [IO.Path]::GetFullPath($root)
$script:UninstallKey = 'mock'
function Get-ItemProperty { return $script:entry }
function Get-RunningMpv { throw 'Unexpected process lookup' }
function Get-MediaExtensions { return 'mp4' }
function Write-Log {}
function Remove-Integration { $script:removed = $true }
function Remove-Files { throw 'Unexpected file removal' }
foreach ($mode in @('InPlace', $null)) {
    $script:entry = @{InstallLocation=$root; InstallMode=$mode}
    $script:removed = $false
    Uninstall-PlayKit -KeepData $false
    if (-not $script:removed) { throw 'Expected integration removal' }
}
$script:entry = @{InstallLocation=$root; InstallMode='Copy'}
if (-not (Test-CopyInstall)) { throw 'Copy install not recognized' }
$script:entry.InstallLocation = $Work
$rejected = $false
try { [void](Test-CopyInstall) } catch { $rejected = $true }
if (-not $rejected) { throw 'Wrong uninstall location accepted' }
Write-Output 'in-place installer smoke passed'
