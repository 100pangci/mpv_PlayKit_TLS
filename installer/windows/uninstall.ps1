#requires -Version 5.1
<#
    mpv PlayKit - Windows uninstaller.

    Removes shortcuts and HKCU registrations. Files belong to the user unless copied by setup.
    Original code, licensed GPL-3.0-or-later.

    GUI:     uninstall.cmd (or the Start Menu shortcut)
    Silent:  powershell -NoProfile -ExecutionPolicy Bypass -File uninstall.ps1 -Silent
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [switch]$KeepUserData
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'language.ps1')
$script:ProgId = 'mpv-playkit'
$script:InstallDir = [IO.Path]::GetFullPath(
    (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)
$script:TargetExe = Join-Path $script:InstallDir 'mpv.exe'
$script:UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\mpv-playkit'

function Write-Log {
    param([string]$Message)
    if (-not $Silent) { Write-Host $Message }
}

function Get-MediaExtensions {
    $list = New-Object System.Collections.Generic.List[string]
    $conf = Join-Path $script:InstallDir 'portable_config\script-opts\uosc.conf'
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

function Get-RunningMpv {
    Get-Process -Name 'mpv' -ErrorAction SilentlyContinue | Where-Object {
        try {
            $_.Path -and ([IO.Path]::GetFullPath($_.Path) -ieq [IO.Path]::GetFullPath($script:TargetExe))
        } catch {
            $false
        }
    }
}

function Remove-OwnedAppPath {
    param([string]$Name, [string]$ExpectedPath)
    $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\$Name"
    if (-not (Test-Path -LiteralPath $key)) { return }
    try {
        $current = (Get-ItemProperty -LiteralPath $key -Name '(default)' -ErrorAction Stop).'(default)'
        if ($current -and ([IO.Path]::GetFullPath($current) -ieq [IO.Path]::GetFullPath($ExpectedPath))) {
            Remove-Item -LiteralPath $key -Recurse -Force
        }
    } catch {
        Write-Log (Get-PlayKitText 'skip_path' $Name $_.Exception.Message)
    }
}

function Remove-Integration {
    param([string[]]$Extensions)

    $startMenu = Join-Path ([Environment]::GetFolderPath('Programs')) 'mpv PlayKit'
    foreach ($name in @('mpv PlayKit.lnk') + $script:UninstallLinks) {
        $path = Join-Path $startMenu $name
        if (Test-PlayKitShortcut $path $script:InstallDir) {
            Remove-Item -LiteralPath $path -Force
        }
    }
    if ((Test-Path -LiteralPath $startMenu -PathType Container) -and
        -not (Get-ChildItem -LiteralPath $startMenu -Force)) {
        [IO.Directory]::Delete($startMenu)
    }
    $desktopShortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'mpv PlayKit.lnk'
    if (Test-PlayKitShortcut $desktopShortcut $script:InstallDir) {
        Remove-Item -LiteralPath $desktopShortcut -Force
    }

    $keys = @(
        'HKCU:\Software\Classes\mpv-playkit',
        'HKCU:\Software\Classes\mpv-playkit.umpv',
        'HKCU:\Software\Classes\Applications\mpv.exe',
        'HKCU:\Software\Classes\Applications\umpv.exe',
        'HKCU:\Software\Classes\*\shell\mpv-playkit',
        'HKCU:\Software\Classes\Directory\shell\mpv-playkit',
        'HKCU:\Software\Classes\SystemFileAssociations\video\OpenWithList\mpv.exe',
        'HKCU:\Software\Classes\SystemFileAssociations\audio\OpenWithList\mpv.exe',
        'HKCU:\Software\Classes\SystemFileAssociations\video\OpenWithList\umpv.exe',
        'HKCU:\Software\Classes\SystemFileAssociations\audio\OpenWithList\umpv.exe',
        'HKCU:\Software\Clients\Media\mpv-playkit',
        'HKCU:\Software\Clients\Media\mpv-playkit-umpv',
        $script:UninstallKey
    )
    foreach ($key in $keys) {
        if (Test-Path -LiteralPath $key) {
            Remove-Item -LiteralPath $key -Recurse -Force
        }
    }

    $registeredApps = 'HKCU:\Software\RegisteredApplications'
    if (Test-Path -LiteralPath $registeredApps) {
        Remove-ItemProperty -Path $registeredApps -Name $script:ProgId -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $registeredApps -Name 'mpv-playkit.umpv' -ErrorAction SilentlyContinue
    }

    Remove-OwnedAppPath -Name 'mpv.exe' -ExpectedPath $script:TargetExe
    Remove-OwnedAppPath -Name 'mpv.com' -ExpectedPath (Join-Path $script:InstallDir 'mpv.com')
    Remove-OwnedAppPath -Name 'umpv.exe' -ExpectedPath (Join-Path $script:InstallDir 'umpv.exe')

    foreach ($ext in $Extensions) {
        foreach ($progId in @($script:ProgId, 'mpv-playkit.umpv')) {
            try {
                $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey(
                    "Software\Classes\.$ext\OpenWithProgids", $true)
                if ($key) {
                    try {
                        $key.DeleteValue($progId, $false)
                    } finally {
                        $key.Dispose()
                    }
                }
            } catch {
                # Protected keys are left untouched; the registration simply never
                # existed for them.
                Write-Log (Get-PlayKitText 'skip_ext' $ext $_.Exception.Message)
            }
        }
        try {
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey(
                'Software\Classes\Applications\umpv.exe\SupportedTypes', $true)
            if ($key) {
                try {
                    $key.DeleteValue(".$ext", $false)
                } finally {
                    $key.Dispose()
                }
            }
        } catch { }
    }
}

function Remove-Files {
    param([bool]$KeepData)

    Set-Location -LiteralPath $env:TEMP
    if ($KeepData) {
        if (Test-Path -LiteralPath $script:InstallDir) {
            Get-ChildItem -LiteralPath $script:InstallDir -Force |
                Where-Object { $_.Name -ne 'portable_config' } |
                ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
        }
        return
    }

    try {
        Remove-Item -LiteralPath $script:InstallDir -Recurse -Force
    } catch {
        # The script itself lives inside the directory; if a handle is still
        # open, let a detached shell remove the rest after we exit.
        Start-Process -FilePath 'cmd.exe' -WindowStyle Hidden -ArgumentList @(
            '/c', "ping 127.0.0.1 -n 3 >nul & rmdir /s /q `"$script:InstallDir`""
        ) | Out-Null
    }
}

function Test-CopyInstall {
    # No mode in legacy registrations. Preserve files unless setup explicitly
    # recorded a copy at this exact path. Never unregister a different copy.
    $entry = Get-ItemProperty -LiteralPath $script:UninstallKey -ErrorAction SilentlyContinue
    if (-not $entry.InstallLocation) {
        throw (Get-PlayKitText 'unregistered')
    }
    $registered = [IO.Path]::GetFullPath($entry.InstallLocation)
    if ($registered.TrimEnd('\') -ine $script:InstallDir.TrimEnd('\')) {
        throw (Get-PlayKitText 'wrong_path' $registered)
    }
    return ($entry.InstallMode -eq 'Copy' -and
        $script:InstallDir -ne [IO.Path]::GetPathRoot($script:InstallDir))
}

function Uninstall-PlayKit {
    param([bool]$KeepData)

    $removeFiles = Test-CopyInstall
    $running = @()
    if ($removeFiles) { $running = @(Get-RunningMpv) }
    if ($running.Count -gt 0) {
        Write-Log (Get-PlayKitText 'closing')
        $running | Stop-Process -Force
        Start-Sleep -Milliseconds 500
    }

    Write-Log (Get-PlayKitText 'removing')
    Remove-Integration -Extensions (Get-MediaExtensions)

    if ($removeFiles) {
        Write-Log (Get-PlayKitText 'deleting')
        Remove-Files -KeepData $KeepData
    }
    Write-Log (Get-PlayKitText 'removed')
}

function Show-Gui {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = (Get-PlayKitText 'remove_title')
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ClientSize = New-Object System.Drawing.Size(520, 190)
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $form.Font = [System.Drawing.SystemFonts]::MessageBoxFont

    $label = New-Object System.Windows.Forms.Label
    $label.Text = (Get-PlayKitText 'remove_path' $script:InstallDir)
    $label.UseMnemonic = $false
    $label.Location = New-Object System.Drawing.Point(16, 16)
    $label.Size = New-Object System.Drawing.Size(488, 44)
    $form.Controls.Add($label)

    $copyInstall = Test-CopyInstall
    $keepBox = New-Object System.Windows.Forms.CheckBox
    $keepBox.Text = (Get-PlayKitText 'keep')
    $keepBox.Location = New-Object System.Drawing.Point(16, 72)
    $keepBox.AutoSize = $true
    if ($copyInstall) {
        $form.Controls.Add($keepBox)
    } else {
        $notice = New-Object System.Windows.Forms.Label
        $notice.Text = (Get-PlayKitText 'keep_all')
        $notice.Location = New-Object System.Drawing.Point(16, 72)
        $notice.Size = New-Object System.Drawing.Size(488, 48)
        $form.Controls.Add($notice)
    }

    $uninstall = New-Object System.Windows.Forms.Button
    $uninstall.Text = (Get-PlayKitText 'remove')
    $uninstall.Location = New-Object System.Drawing.Point(260, 136)
    $uninstall.Size = New-Object System.Drawing.Size(126, 32)
    $form.Controls.Add($uninstall)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = (Get-PlayKitText 'cancel')
    $cancel.Location = New-Object System.Drawing.Point(394, 136)
    $cancel.Size = New-Object System.Drawing.Size(110, 32)
    $cancel.Add_Click({ $form.Close() })
    $form.Controls.Add($cancel)

    $uninstall.Add_Click({
        $answer = [System.Windows.Forms.MessageBox]::Show(
            $form, (Get-PlayKitText 'confirm'), 'mpv PlayKit', 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
        $uninstall.Enabled = $false
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $form.Refresh()
        try {
            Uninstall-PlayKit -KeepData $keepBox.Checked
            $form.Close()
            [System.Windows.Forms.MessageBox]::Show(
                (Get-PlayKitText 'uninstalled'), 'mpv PlayKit', 'OK', 'Information') | Out-Null
        } catch {
            $uninstall.Enabled = $true
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            [System.Windows.Forms.MessageBox]::Show(
                $form, $_.Exception.Message, (Get-PlayKitText 'remove_failed'), 'OK', 'Error') | Out-Null
        }
    })

    $form.AcceptButton = $uninstall
    $form.CancelButton = $cancel
    [void]$form.ShowDialog()
}

try {
    if ($Silent) {
        Uninstall-PlayKit -KeepData ([bool]$KeepUserData)
        exit 0
    }
    Show-Gui
    exit 0
} catch {
    if ($Silent) {
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
    }
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, (Get-PlayKitText 'remove_failed'), 'OK', 'Error') | Out-Null
    exit 1
}
