#requires -Version 5.1
<#
    mpv PlayKit - Windows installer.

    Registers the extracted package in place for the current user, creates
    Start Menu/desktop shortcuts and registers "Open with" entries and context
    menu verbs under HKCU only (no administrator rights, no system-wide
    changes).  Original code, licensed GPL-3.0-or-later.

    GUI:     install.cmd
    Silent:  powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Silent
#>
[CmdletBinding()]
param(
    [string]$InstallDir = '',
    [switch]$Silent,
    [switch]$NoDesktopShortcut,
    [switch]$NoStartMenuShortcut,
    [switch]$NoContextMenu,
    [switch]$NoFileAssociations,
    [switch]$Launch,
    [Parameter(DontShow = $true)]
    [switch]$GuiWorker
)

$ErrorActionPreference = 'Stop'
$script:ProgId = 'mpv-playkit'
$script:UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\mpv-playkit'

$script:PackageRoot = [IO.Path]::GetFullPath(
    (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)
# The GUI and its worker always register the folder containing mpv.exe.
# Preserve explicit copy installs for existing unattended deployment scripts.
if ($Silent -and $InstallDir) {
    $InstallDir = [IO.Path]::GetFullPath($InstallDir)
} else {
    $InstallDir = $script:PackageRoot
}
. (Join-Path $PSScriptRoot 'language.ps1') -PreferenceRoot $InstallDir
if ($InstallDir.TrimEnd('\') -ieq $script:PackageRoot.TrimEnd('\')) {
    $InstallDir = $script:PackageRoot
} elseif ($InstallDir -eq [IO.Path]::GetPathRoot($InstallDir)) {
    throw (Get-PlayKitText 'unique')
} else {
    $InstallDir = $InstallDir.TrimEnd('\')
}
$script:TargetExe = Join-Path $InstallDir 'mpv.exe'

function Write-Log {
    param([string]$Message)
    if (-not $Silent) { Write-Host $Message }
}

function Get-PackageVersion {
    $meta = Join-Path $script:PackageRoot 'playkit-version.json'
    if (Test-Path -LiteralPath $meta) {
        try {
            $info = Get-Content -LiteralPath $meta -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($info.playkit_version) { return [string]$info.playkit_version }
        } catch { }
    }
    return 'unknown'
}

function Get-RepositoryUrl {
    $meta = Join-Path $script:PackageRoot 'manifest.json'
    if (Test-Path -LiteralPath $meta) {
        try {
            $info = Get-Content -LiteralPath $meta -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($info.repository) { return [string]$info.repository }
        } catch { }
    }
    return ''
}

function Get-RunningMpv {
    Get-Process -Name 'mpv' -ErrorAction SilentlyContinue | Where-Object {
        try {
            $_.Path -and ([IO.Path]::GetFullPath($_.Path) -ieq [IO.Path]::GetFullPath($script:TargetExe))
        } catch {
            $false
        }
    }
}

function Invoke-Updater {
    param([string]$Root, [string[]]$Arguments)
    $updater = Join-Path $Root 'updater\playkit-updater.exe'
    if (-not (Test-Path -LiteralPath $updater)) {
        return $false
    }
    & $updater @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw (Get-PlayKitText 'updater_exit' $LASTEXITCODE ($Arguments -join ' '))
    }
    return $true
}

function Copy-Package {
    param([string]$Source, [string]$Target)
    $sourceFull = [IO.Path]::GetFullPath($Source).TrimEnd('\')
    $targetFull = [IO.Path]::GetFullPath($Target).TrimEnd('\')
    New-Item -ItemType Directory -Force -Path $targetFull | Out-Null
    if ($sourceFull -ieq $targetFull) { return }

    # Capture direct edits before the old official configuration is replaced.
    # The new package is then copied over the installation, preserving user/
    # (and runtime state) and re-applying the captured patches afterwards.
    if (Test-Path -LiteralPath (Join-Path $targetFull 'playkit-version.json')) {
        $oldVersion = 'unknown'
        try {
            $oldMeta = Get-Content -Raw -LiteralPath (Join-Path $targetFull 'playkit-version.json') | ConvertFrom-Json
            if ($oldMeta.playkit_version) {
                $oldVersion = ([string]$oldMeta.playkit_version) -replace '[^0-9A-Za-z._-]', '_'
            }
        } catch {
            Write-Log (Get-PlayKitText 'unknown')
        }
        Write-Log (Get-PlayKitText 'saving')
        try {
            $captured = Invoke-Updater -Root $targetFull -Arguments @('capture', '--root', $targetFull, '--quiet')
            if (-not $captured) {
                # A pre-updater install has no helper to capture direct edits.
                # Keep the old generated configs before the new package replaces
                # them; the updater can only migrate files it can still read.
                $backupRoot = Join-Path $targetFull "portable_config\user\backup\pre-update-$oldVersion"
                foreach ($relative in @('mpv.conf', 'input.conf', 'profiles.conf', 'platform.conf')) {
                    $source = Join-Path $targetFull "portable_config\$relative"
                    if (Test-Path -LiteralPath $source) {
                        $destination = Join-Path $backupRoot $relative
                        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
                        Copy-Item -LiteralPath $source -Destination $destination -Force
                    }
                }
                $scriptOpts = Join-Path $targetFull 'portable_config\script-opts'
                if (Test-Path -LiteralPath $scriptOpts) {
                    Get-ChildItem -LiteralPath $scriptOpts -Filter '*.conf' -File | ForEach-Object {
                        $destination = Join-Path $backupRoot "script-opts\$($_.Name)"
                        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
                        Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
                    }
                }
                Write-Log (Get-PlayKitText 'backup' $backupRoot)
            }
        } catch {
            throw (Get-PlayKitText 'save_failed' $_.Exception.Message)
        }
    }

    # Copy the package while leaving the target's playback state in place.
    $copyRoots = @(
        @{ Relative = ''; Exclude = @('portable_config') },
        @{ Relative = 'portable_config'; Exclude = @(
            '.playkit', 'user', '_cache', 'watch_later', 'saved-props.json', 'update-check-state.json'
        ) },
        @{ Relative = 'portable_config\.playkit'; Exclude = @('update-status.json', 'updater.log') }
    )
    foreach ($root in $copyRoots) {
        $from = Join-Path $sourceFull $root.Relative
        if (-not (Test-Path -LiteralPath $from -PathType Container)) { continue }
        $to = Join-Path $targetFull $root.Relative
        New-Item -ItemType Directory -Force -Path $to | Out-Null
        Get-ChildItem -LiteralPath $from -Force | Where-Object {
            $_.Name -notin $root.Exclude
        } | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $to -Recurse -Force
        }
    }
    # A portable source may already contain real history, scripts and patches.
    # Seed only the documentation shipped by build/userstate.py, never replace
    # anything owned by the target (including patches written by capture).
    foreach ($subdir in @('', 'patches', 'scripts', 'fonts', 'script-opts', 'data')) {
        $relative = Join-Path 'portable_config\user' $subdir
        $to = Join-Path $targetFull $relative
        New-Item -ItemType Directory -Force -Path $to | Out-Null
        $readme = Join-Path (Join-Path $sourceFull $relative) 'README.md'
        if ((Test-Path -LiteralPath $readme -PathType Leaf) -and
            -not (Test-Path -LiteralPath (Join-Path $to 'README.md'))) {
            Copy-Item -LiteralPath $readme -Destination $to
        }
    }
    # Runtime status belongs to this installation, not to the package.  Keep
    # saved properties, watch-later data and update-check state; only remove
    # files that would show a stale update result.
    foreach ($relative in @(
        'portable_config\.playkit\update-status.json',
        'portable_config\.playkit\updater.log'
    )) {
        $path = Join-Path $targetFull $relative
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Force
        }
    }
}

function New-Shortcut {
    param(
        [string]$Path,
        [string]$TargetPath,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [string]$IconLocation = '',
        [string]$Description = ''
    )
    if ((Test-Path -LiteralPath $Path) -and -not (Test-PlayKitShortcut $Path $WorkingDirectory)) { return }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $shell.CreateShortcut($Path)
        $shortcut.TargetPath = $TargetPath
        if ($Arguments) { $shortcut.Arguments = $Arguments }
        if ($WorkingDirectory) { $shortcut.WorkingDirectory = $WorkingDirectory }
        if ($IconLocation) { $shortcut.IconLocation = $IconLocation }
        if ($Description) { $shortcut.Description = $Description }
        $shortcut.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
}

function Set-RegNone {
    param([string]$KeyPath, [string]$Name)
    $hive = [Microsoft.Win32.Registry]::CurrentUser
    # An existing OpenWithProgids key can be writable even when its parent
    # does not allow creating subkeys. Do not attempt to recreate it.
    $key = $hive.OpenSubKey($KeyPath, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
        [System.Security.AccessControl.RegistryRights]::SetValue)
    if (-not $key) { $key = $hive.CreateSubKey($KeyPath) }
    try {
        $key.SetValue($Name, [byte[]]::new(0), [Microsoft.Win32.RegistryValueKind]::None)
    } finally {
        $key.Dispose()
    }
}

function Set-RegString {
    param(
        [string]$KeyPath,
        [AllowEmptyString()][string]$Name,
        [string]$Value
    )
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($KeyPath)
    try {
        $key.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]::String)
    } finally {
        $key.Dispose()
    }
}

function Send-ShellAssociationChange {
    # Run in the installer worker. Do not wait for Explorer to handle the notification.
    try {
        if (-not ('PlayKit.ShellAssociations' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PlayKit {
    public static class ShellAssociations {
        [DllImport("shell32.dll", ExactSpelling = true)]
        public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
    }
}
'@
        }
        # SHCNE_ASSOCCHANGED, SHCNF_IDLIST | SHCNF_FLUSHNOWAIT
        [PlayKit.ShellAssociations]::SHChangeNotify(0x08000000, 0x2000, [IntPtr]::Zero, [IntPtr]::Zero)
    } catch {
        Write-Log (Get-PlayKitText 'refresh' $_.Exception.Message)
    }
}

function Get-MediaExtensions {
    $list = New-Object System.Collections.Generic.List[string]
    $conf = Join-Path $script:PackageRoot 'portable_config\script-opts\uosc.conf'
    if (Test-Path -LiteralPath $conf) {
        foreach ($line in Get-Content -LiteralPath $conf -Encoding UTF8) {
            if ($line -match '^\s*(video|audio|image|subtitle)_types\s*=\s*(.+)$') {
                foreach ($item in $matches[2].Split(',')) {
                    $ext = $item.Trim().TrimStart('.').ToLowerInvariant()
                    if ($ext -match '^[a-z0-9]{1,10}$' -and -not $list.Contains($ext)) {
                        $list.Add($ext)
                    }
                }
            }
        }
    }
    if ($list.Count -eq 0) {
        foreach ($ext in @('mkv', 'mp4', 'webm', 'avi', 'mov', 'flac', 'mp3', 'opus', 'wav')) {
            $list.Add($ext)
        }
    }
    return $list.ToArray()
}

function Register-Integration {
    param(
        [string]$Target,
        [string]$ExePath,
        [string[]]$Extensions,
        [bool]$ContextMenu,
        [bool]$FileAssociations,
        [string]$Version,
        [string]$Repository
    )

    $classes = 'HKCU:\Software\Classes'
    $icon = Join-Path $Target 'installer\windows\mpv-playkit.ico'

    $progRoot = Join-Path $classes $script:ProgId
    New-Item -Path "$progRoot\DefaultIcon" -Force | Out-Null
    New-Item -Path "$progRoot\shell\open\command" -Force | Out-Null
    New-Item -Path "$progRoot\shell\play\command" -Force | Out-Null
    Set-ItemProperty -Path $progRoot -Name '(default)' -Value (Get-PlayKitText 'media')
    Set-ItemProperty -Path $progRoot -Name 'FriendlyTypeName' -Value (Get-PlayKitText 'media')
    New-ItemProperty -Path $progRoot -Name 'EditFlags' -PropertyType DWord -Value 65536 -Force | Out-Null
    Set-ItemProperty -Path "$progRoot\DefaultIcon" -Name '(default)' -Value "$icon,0"
    # Match mpv's own registration: the default verb is "play"; the duplicate
    # "open" verb is hidden from the context menu.
    Set-ItemProperty -Path "$progRoot\shell" -Name '(default)' -Value 'play'
    Set-ItemProperty -Path "$progRoot\shell\open" -Name 'LegacyDisable' -Value ''
    Set-ItemProperty -Path "$progRoot\shell\open\command" -Name '(default)' -Value "`"$ExePath`" `"%1`""
    Set-ItemProperty -Path "$progRoot\shell\play" -Name '(default)' -Value (Get-PlayKitText 'play')
    Set-ItemProperty -Path "$progRoot\shell\play\command" -Name '(default)' -Value "`"$ExePath`" `"%1`""

    $appRoot = Join-Path $classes 'Applications\mpv.exe'
    New-Item -Path "$appRoot\DefaultIcon" -Force | Out-Null
    New-Item -Path "$appRoot\shell\open\command" -Force | Out-Null
    New-Item -Path "$appRoot\SupportedTypes" -Force | Out-Null
    Set-ItemProperty -Path $appRoot -Name '(default)' -Value 'mpv PlayKit'
    Set-ItemProperty -Path $appRoot -Name 'FriendlyAppName' -Value 'mpv PlayKit'
    Set-ItemProperty -Path $appRoot -Name 'ApplicationCompany' -Value 'mpv PlayKit TLS contributors'
    Set-ItemProperty -Path "$appRoot\DefaultIcon" -Name '(default)' -Value "$icon,0"
    Set-ItemProperty -Path "$appRoot\shell\open\command" -Name '(default)' -Value "`"$ExePath`" `"%1`""

    # Per-user "App Paths": lets ShellExecute/Run find mpv.exe and mpv.com.
    $appPaths = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths'
    $appPathEntries = @(
        @{ Name = 'mpv.exe'; Path = $ExePath },
        @{ Name = 'mpv.com'; Path = (Join-Path $Target 'mpv.com') }
    )
    foreach ($entry in $appPathEntries) {
        $key = Join-Path $appPaths $entry.Name
        New-Item -Path $key -Force | Out-Null
        Set-ItemProperty -Path $key -Name '(default)' -Value $entry.Path
        Set-ItemProperty -Path $key -Name 'Path' -Value $Target
    }
    New-ItemProperty -Path (Join-Path $appPaths 'mpv.exe') -Name 'UseUrl' -PropertyType DWord -Value 1 -Force | Out-Null

    if ($FileAssociations) {
        # "Default Programs" entry: Windows Settings > Default Apps can list
        # mpv PlayKit and let the user choose it for the registered types.
        $capabilities = 'HKCU:\Software\Clients\Media\mpv-playkit\Capabilities'
        New-Item -Path "$capabilities\FileAssociations" -Force | Out-Null
        Set-ItemProperty -Path $capabilities -Name 'ApplicationName' -Value 'mpv PlayKit'
        Set-ItemProperty -Path $capabilities -Name 'ApplicationDescription' -Value (Get-PlayKitText 'player')
        Set-RegString -KeyPath 'Software\RegisteredApplications' -Name $script:ProgId `
            -Value 'Software\Clients\Media\mpv-playkit\Capabilities'

        # Match the original registration: offer mpv PlayKit in the "Open
        # with" list for every video/audio file, not only the extensions
        # enumerated below.
        foreach ($perceived in @('video', 'audio')) {
            New-Item -Path "HKCU:\Software\Classes\SystemFileAssociations\$perceived\OpenWithList\mpv.exe" -Force | Out-Null
        }

        foreach ($ext in $Extensions) {
            # SupportedTypes holds value names (".mkv" -> empty), not subkeys;
            # Windows reads it to decide which files the application opens.
            try {
                Set-RegNone -KeyPath 'Software\Classes\Applications\mpv.exe\SupportedTypes' -Name ".$ext"
            } catch {
                Write-Log (Get-PlayKitText 'skip_supported' $ext $_.Exception.Message)
            }
            Set-ItemProperty -Path "$capabilities\FileAssociations" -Name ".$ext" -Value $script:ProgId
            try {
                Set-RegNone -KeyPath "Software\Classes\.$ext\OpenWithProgids" -Name $script:ProgId
            } catch {
                # Some file types have protected OpenWithProgids keys (for
                # example when another player owns them).  Registering the
                # remaining types must still succeed.
                Write-Log (Get-PlayKitText 'skip_open' $ext $_.Exception.Message)
            }
        }
    }

    if ($ContextMenu) {
        $fileVerb = 'Software\Classes\*\shell\mpv-playkit'
        Set-RegString -KeyPath $fileVerb -Name '' -Value (Get-PlayKitText 'play_with')
        Set-RegString -KeyPath $fileVerb -Name 'Icon' -Value "$icon,0"
        Set-RegString -KeyPath $fileVerb -Name 'MultiSelectModel' -Value 'Player'
        Set-RegString -KeyPath "$fileVerb\command" -Name '' -Value "`"$ExePath`" `"%1`""

        $dirVerb = Join-Path $classes 'Directory\shell\mpv-playkit'
        New-Item -Path "$dirVerb\command" -Force | Out-Null
        Set-ItemProperty -Path $dirVerb -Name '(default)' -Value (Get-PlayKitText 'play_folder')
        Set-ItemProperty -Path $dirVerb -Name 'Icon' -Value "$icon,0"
        Set-ItemProperty -Path "$dirVerb\command" -Name '(default)' -Value "`"$ExePath`" `"%1`""
    }

    New-Item -Path $script:UninstallKey -Force | Out-Null
    Set-ItemProperty -Path $script:UninstallKey -Name 'DisplayName' -Value 'mpv PlayKit'
    Set-ItemProperty -Path $script:UninstallKey -Name 'DisplayVersion' -Value $Version
    Set-ItemProperty -Path $script:UninstallKey -Name 'DisplayIcon' -Value "$icon,0"
    Set-ItemProperty -Path $script:UninstallKey -Name 'Publisher' -Value 'mpv PlayKit TLS contributors'
    Set-ItemProperty -Path $script:UninstallKey -Name 'InstallLocation' -Value $Target
    $mode = if ($Target -ieq $script:PackageRoot) { 'InPlace' } else { 'Copy' }
    Set-ItemProperty -Path $script:UninstallKey -Name 'InstallMode' -Value $mode
    $uninstallScript = Join-Path $Target 'installer\windows\uninstall.ps1'
    $uninstallCommand = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$uninstallScript`""
    Set-ItemProperty -Path $script:UninstallKey -Name 'UninstallString' -Value $uninstallCommand
    Set-ItemProperty -Path $script:UninstallKey -Name 'QuietUninstallString' -Value "$uninstallCommand -Silent"
    if ($Repository) {
        Set-ItemProperty -Path $script:UninstallKey -Name 'URLInfoAbout' -Value $Repository
    }
    New-ItemProperty -Path $script:UninstallKey -Name 'NoModify' -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $script:UninstallKey -Name 'NoRepair' -PropertyType DWord -Value 1 -Force | Out-Null
    if ($FileAssociations -or $ContextMenu) { Send-ShellAssociationChange }
}

function Assert-PlayKitPackage([string]$Source, [string]$Target) {
    if (-not (Test-Path -LiteralPath (Join-Path $Source 'mpv.exe') -PathType Leaf)) {
        throw (Get-PlayKitText 'missing_mpv' $Source)
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Source 'portable_config') -PathType Container)) {
        throw (Get-PlayKitText 'missing_config' $Source)
    }
    if ($Source -ine $Target -and
        -not (Test-Path -LiteralPath (Join-Path $Source 'updater\playkit-updater.exe') -PathType Leaf)) {
        throw (Get-PlayKitText 'missing_helper' $Source)
    }
    # Never register diagnostics or internal keys as shell display names.
    foreach ($key in @('media', 'play', 'player', 'play_with', 'play_folder', 'remove_title')) {
        [void](Get-PlayKitText $key -Required)
    }
}

function Install-PlayKit {
    param(
        [string]$Source,
        [string]$Target,
        [bool]$DesktopShortcut,
        [bool]$StartMenuShortcut,
        [bool]$ContextMenu,
        [bool]$FileAssociations
    )

    Assert-PlayKitPackage $Source $Target

    # Registration alone must never rewrite a working portable configuration.
    if ($Source -ine $Target) {
        Write-Log (Get-PlayKitText 'copy')
        Copy-Package -Source $Source -Target $Target
        if (-not (Test-Path -LiteralPath (Join-Path $Target 'updater\playkit-updater.exe') -PathType Leaf)) {
            throw (Get-PlayKitText 'missing_helper' $Target)
        }
        Write-Log (Get-PlayKitText 'apply')
        Invoke-Updater -Root $Target -Arguments @('repair', '--root', $Target, '--quiet') | Out-Null
    }

    $exe = Join-Path $Target 'mpv.exe'
    $icon = Join-Path $Target 'installer\windows\mpv-playkit.ico'
    $version = Get-PackageVersion
    $repository = Get-RepositoryUrl

    if ($StartMenuShortcut) {
        $startMenu = Join-Path ([Environment]::GetFolderPath('Programs')) 'mpv PlayKit'
        New-Item -ItemType Directory -Force -Path $startMenu | Out-Null
        New-Shortcut -Path (Join-Path $startMenu 'mpv PlayKit.lnk') -TargetPath $exe `
            -WorkingDirectory $Target -IconLocation "$icon,0" -Description 'mpv PlayKit'
        $uninstallScript = Join-Path $Target 'installer\windows\uninstall.ps1'
        # Link names are fixed, never read from a translated string or a user value.
        $removeLink = $script:UninstallLinks[$script:PlayKitColumn]
        New-Shortcut -Path (Join-Path $startMenu $removeLink) -TargetPath 'powershell.exe' `
            -Arguments "-NoProfile -ExecutionPolicy Bypass -File `"$uninstallScript`"" `
            -WorkingDirectory $Target -IconLocation "$icon,0" -Description (Get-PlayKitText 'remove_title')
        foreach ($name in $script:UninstallLinks) {
            if ($name -ne $removeLink) {
                $previous = Join-Path $startMenu $name
                if (Test-PlayKitShortcut $previous $Target) {
                    Remove-Item -LiteralPath $previous -Force
                }
            }
        }
    }

    if ($DesktopShortcut) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        New-Shortcut -Path (Join-Path $desktop 'mpv PlayKit.lnk') -TargetPath $exe `
            -WorkingDirectory $Target -IconLocation "$icon,0" -Description 'mpv PlayKit'
    }

    Write-Log (Get-PlayKitText 'register')
    Register-Integration -Target $Target -ExePath $exe -Extensions (Get-MediaExtensions) `
        -ContextMenu $ContextMenu -FileAssociations $FileAssociations `
        -Version $version -Repository $repository
}

function Show-Gui {
    Assert-PlayKitPackage $script:PackageRoot $InstallDir
    [void](Get-PlayKitText 'title' -Required)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = (Get-PlayKitText 'title')
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ClientSize = New-Object System.Drawing.Size(560, 340)
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $form.Font = [System.Drawing.SystemFonts]::MessageBoxFont

    $label = New-Object System.Windows.Forms.Label
    $label.Text = (Get-PlayKitText 'in_place')
    $label.Location = New-Object System.Drawing.Point(16, 16)
    $label.AutoSize = $true
    $form.Controls.Add($label)

    $location = New-Object System.Windows.Forms.Label
    $location.Location = New-Object System.Drawing.Point(16, 42)
    $location.Size = New-Object System.Drawing.Size(528, 28)
    $location.AutoEllipsis = $true
    $location.UseMnemonic = $false
    $location.Text = $script:PackageRoot
    $form.Controls.Add($location)

    $desktopBox = New-Object System.Windows.Forms.CheckBox
    $desktopBox.Text = (Get-PlayKitText 'desktop')
    $desktopBox.Location = New-Object System.Drawing.Point(16, 84)
    $desktopBox.AutoSize = $true
    $desktopBox.Checked = $true
    $form.Controls.Add($desktopBox)

    $startBox = New-Object System.Windows.Forms.CheckBox
    $startBox.Text = (Get-PlayKitText 'start_menu')
    $startBox.Location = New-Object System.Drawing.Point(16, 112)
    $startBox.AutoSize = $true
    $startBox.Checked = $true
    $form.Controls.Add($startBox)

    $contextBox = New-Object System.Windows.Forms.CheckBox
    $contextBox.Text = (Get-PlayKitText 'context')
    $contextBox.Location = New-Object System.Drawing.Point(16, 140)
    $contextBox.AutoSize = $true
    $contextBox.Checked = $true
    $form.Controls.Add($contextBox)

    $assocBox = New-Object System.Windows.Forms.CheckBox
    $assocBox.Text = (Get-PlayKitText 'associate')
    $assocBox.Location = New-Object System.Drawing.Point(16, 168)
    $assocBox.AutoSize = $true
    $assocBox.Checked = $true
    $form.Controls.Add($assocBox)

    $status = New-Object System.Windows.Forms.Label
    $status.Text = (Get-PlayKitText 'user_scope')
    $status.Location = New-Object System.Drawing.Point(16, 206)
    $status.Size = New-Object System.Drawing.Size(528, 66)
    $form.Controls.Add($status)

    $install = New-Object System.Windows.Forms.Button
    $install.Text = (Get-PlayKitText 'install')
    $install.Location = New-Object System.Drawing.Point(316, 284)
    $install.Size = New-Object System.Drawing.Size(110, 32)

    $defaults = New-Object System.Windows.Forms.Button
    $defaults.Text = (Get-PlayKitText 'default')
    $defaults.Location = New-Object System.Drawing.Point(16, 284)
    $defaults.Size = New-Object System.Drawing.Size(220, 32)
    $defaults.Visible = $false
    $defaults.Add_Click({
        try {
            $app = [Uri]::EscapeDataString($script:ProgId)
            Start-Process -FilePath "ms-settings:defaultapps?registeredAppUser=$app"
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                $form, (Get-PlayKitText 'default_manual'),
                (Get-PlayKitText 'default_failed'), 'OK', 'Warning') | Out-Null
        }
    })
    $form.Controls.Add($defaults)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = (Get-PlayKitText 'cancel')
    $cancel.Location = New-Object System.Drawing.Point(434, 284)
    $cancel.Size = New-Object System.Drawing.Size(110, 32)
    $cancel.Add_Click({ $form.Close() })
    $form.Controls.Add($cancel)

    $installerScript = $PSCommandPath
    $worker = @{ Runspace = $null; PowerShell = $null; Result = $null }
    $launchButton = New-Object System.Windows.Forms.Button
    $launchButton.Text = (Get-PlayKitText 'launch')
    $launchButton.Location = $install.Location
    $launchButton.Size = $install.Size
    $launchButton.Visible = $false
    $launchButton.Add_Click({
        try {
            Start-Process -FilePath (Join-Path $script:PackageRoot 'mpv.exe') -WorkingDirectory $script:PackageRoot
            $form.Close()
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                $form, $_.Exception.Message, (Get-PlayKitText 'launch_failed'), 'OK', 'Error') | Out-Null
        }
    })
    $form.Controls.Add($launchButton)

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 150
    $setInstalling = {
        param([bool]$Busy)
        foreach ($control in @($desktopBox, $startBox, $contextBox, $assocBox, $install, $cancel)) {
            $control.Enabled = -not $Busy
        }
        $form.UseWaitCursor = $Busy
    }
    $disposeWorker = {
        if ($worker.PowerShell) {
            $worker.PowerShell.Dispose()
            $worker.PowerShell = $null
        }
        if ($worker.Runspace) {
            $worker.Runspace.Dispose()
            $worker.Runspace = $null
        }
        $worker.Result = $null
    }
    $showFailure = {
        param([string]$Message)
        & $setInstalling $false
        $status.Text = (Get-PlayKitText 'failed')
        [System.Windows.Forms.MessageBox]::Show($form, $Message, (Get-PlayKitText 'install_failed'), 'OK', 'Error') | Out-Null
    }

    $form.Add_FormClosing({
        param($sender, $eventArgs)
        # Do not interrupt a registry update.
        if ($timer.Enabled) { $eventArgs.Cancel = $true }
    })
    $timer.Add_Tick({
        if (-not $worker.Result.IsCompleted) { return }
        $timer.Stop()
        $failure = $null
        try {
            $worker.PowerShell.EndInvoke($worker.Result) | Out-Null
        } catch {
            $failure = $_.Exception.GetBaseException().Message
        } finally {
            & $disposeWorker
        }
        if ($null -ne $failure) {
            & $showFailure $failure
            return
        }

        $status.Text = (Get-PlayKitText 'done')
        if ($assocBox.Checked) {
            $status.Text += [Environment]::NewLine + (Get-PlayKitText 'default_unchanged')
            $defaults.Visible = $true
        }
        $form.UseWaitCursor = $false
        $install.Visible = $false
        $launchButton.Visible = $true
        $cancel.Text = (Get-PlayKitText 'close')
        $cancel.Enabled = $true
        $form.AcceptButton = $launchButton
        [void]$cancel.Focus()
    })

    $install.Add_Click({
        $running = @(Get-RunningMpv)
        if ($running.Count -gt 0) {
            [System.Windows.Forms.MessageBox]::Show($form, (Get-PlayKitText 'close_first'), 'mpv PlayKit', 'OK', 'Warning') | Out-Null
            return
        }

        & $setInstalling $true
        $status.Text = (Get-PlayKitText 'installing')
        try {
            # Use an STA runspace for WScript.Shell and retain console logging.
            $worker.Runspace = [RunspaceFactory]::CreateRunspace($Host)
            $worker.Runspace.ApartmentState = 'STA'
            $worker.Runspace.Open()
            $worker.PowerShell = [PowerShell]::Create()
            $worker.PowerShell.Runspace = $worker.Runspace
            $options = @{
                GuiWorker = $true
                NoDesktopShortcut = -not $desktopBox.Checked
                NoStartMenuShortcut = -not $startBox.Checked
                NoContextMenu = -not $contextBox.Checked
                NoFileAssociations = -not $assocBox.Checked
            }
            [void]$worker.PowerShell.AddCommand($installerScript).AddParameters($options)
            $worker.Result = $worker.PowerShell.BeginInvoke()
            $timer.Start()
        } catch {
            & $disposeWorker
            & $showFailure $_.Exception.GetBaseException().Message
        }
    })
    $form.Controls.Add($install)

    $form.AcceptButton = $install
    $form.CancelButton = $cancel
    try {
        [void]$form.ShowDialog()
    } finally {
        $timer.Dispose()
        & $disposeWorker
        $form.Dispose()
    }
}

try {
    if ($Silent -or $GuiWorker) {
        $running = @(Get-RunningMpv)
        if ($running.Count -gt 0) {
            throw (Get-PlayKitText 'close_first')
        }
        Install-PlayKit -Source $script:PackageRoot -Target $InstallDir `
            -DesktopShortcut (-not $NoDesktopShortcut) -StartMenuShortcut (-not $NoStartMenuShortcut) `
            -ContextMenu (-not $NoContextMenu) -FileAssociations (-not $NoFileAssociations)
        if ($GuiWorker) { return }
        if ($Launch) {
            Start-Process -FilePath $script:TargetExe -WorkingDirectory $InstallDir
        }
        exit 0
    }

    Show-Gui
    exit 0
} catch {
    if ($GuiWorker) { throw }
    if ($Silent) {
        [Console]::Error.WriteLine($_.Exception.Message)
        [Console]::Error.WriteLine($_.ScriptStackTrace)
        exit 1
    }
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, (Get-PlayKitText 'install_failed'), 'OK', 'Error') | Out-Null
    exit 1
}
