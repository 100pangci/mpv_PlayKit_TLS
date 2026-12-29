# Dot-sourced only in temporary package copies. Real Windows shortcuts are
# confined to the fixture's Programs and Desktop directories. Capture every
# registration call without opening HKCU or notifying Explorer.
if ($PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1) {
    throw 'Expected Windows PowerShell 5.1'
}
$testRoot = $env:PLAYKIT_TEST_ROOT
if (-not $testRoot -or -not [IO.Directory]::Exists($testRoot)) { throw 'No fixture directory' }
New-PSDrive -Name Fixture -PSProvider FileSystem -Root $testRoot | Out-Null

function Get-PlayKitUserLanguages { return @('fr-FR', $env:PLAYKIT_TEST_LANGUAGE) }
function Get-RunningMpv {}
function Invoke-Updater { return $true }
function Send-ShellAssociationChange {}
function Set-RegNone {}
function Remove-ValueIfPresent {}
function Get-ItemProperty {
    return @{InstallLocation=$script:InstallDir; InstallMode='InPlace'}
}
function New-Item {
    param($Path, $ItemType, [switch]$Force)
    if ($Path -like 'Fixture:*') { return }
    if ($ItemType -ne 'Directory') { throw "Unexpected path: $Path" }
    [IO.Directory]::CreateDirectory($Path)
}
function Set-RegString {
    param($KeyPath, $Name, $Value)
    $entry = @{path=$KeyPath; name=$Name; value=$Value} | ConvertTo-Json -Compress
    [IO.File]::AppendAllText((Join-Path $testRoot 'registry.jsonl'), $entry + [Environment]::NewLine)
}
function Set-ItemProperty {
    param($Path, $Name, $Value)
    if ($Path -notlike 'Fixture:\*') { throw "Unexpected registry path: $Path" }
    Set-RegString $Path.Substring('Fixture:\'.Length) $Name $Value
}
function New-ItemProperty {
    param($Path, $Name, $Value, $PropertyType, [switch]$Force)
    Set-ItemProperty $Path $Name $Value
}
