#requires -Version 5.1
# Installer-only. Normal player startup does not use PowerShell.
param([switch]$MissingPlayer, [string]$PreferenceRoot)

# WinForms receives Unicode strings directly. Use UTF-8 for redirected output.
try {
    if ([Console]::IsOutputRedirected -or [Console]::IsErrorRedirected) {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    }
} catch { }

function ConvertTo-PlayKitLanguage([string]$Value) {
    $clean = $Value.Trim()
    if ($clean -cmatch '[^A-Za-z0-9_.@-]') { return }
    $tag = ($clean.ToLowerInvariant().Replace('_','-') -split '[.@]', 2)[0]
    if ($tag -notmatch '^[a-z]+(-[a-z0-9]+)*$') { return }
    $parts = $tag.Split('-')
    switch ($parts[0]) {
        'en' { return 'en' }
        'ja' { return 'ja' }
        'zh' {
            $result = 'zh-Hans'
            foreach ($part in $parts) {
                if ($part.Length -eq 1) { break }
                if ($part -eq 'hans') { return 'zh-Hans' }
                if ($part -eq 'hant') { return 'zh-Hant' }
                if ($part -in @('hk', 'tw', 'mo')) { $result = 'zh-Hant' }
            }
            return $result
        }
    }
}

function Get-PlayKitUserLanguages {
    try {
        if (-not ('PlayKit.DisplayLanguages' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PlayKit {
    public static class DisplayLanguages {
        [DllImport("kernel32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
        static extern bool GetUserPreferredUILanguages(uint flags, out uint count,
            [Out] char[] buffer, ref uint length);
        public static string[] Read() {
            const uint MUI_LANGUAGE_NAME = 8;
            uint count, size = 0;
            if (!GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, out count, null, ref size)
                    || size < 2 || size > 65536) return new string[0];
            char[] buffer = new char[size];
            if (!GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, out count, buffer, ref size)
                    || size > buffer.Length || size < 2 || count == 0
                    || buffer[size-1] != 0 || buffer[size-2] != 0) return new string[0];
            string[] tags = new string(buffer, 0, (int)size-2).Split((char)0);
            return tags.Length == count ? tags : new string[0];
        }
    }
}
'@
        }
        return [PlayKit.DisplayLanguages]::Read()
    } catch { return @() }
}

function Resolve-PlayKitLanguage([string]$PreferencePath) {
    try {
        $item = Get-Item -LiteralPath $PreferencePath -ErrorAction Stop
        if ($item.Length -le 128) {
            $saved = ConvertTo-PlayKitLanguage ([IO.File]::ReadAllText($PreferencePath))
            if ($saved) { return $saved }
        }
    } catch { }
    foreach ($candidate in (Get-PlayKitUserLanguages)) {
        $language = ConvertTo-PlayKitLanguage $candidate
        if ($language) { return $language }
    }
    return 'en'
}

function Read-PlayKitCatalog([string]$Path) {
    try { return [IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop }
    catch { return @{} }
}

$script:InstallerRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# Only the preference comes from the destination. Use this package's catalogs
# even when registering another installation with an older configuration.
if (-not $PreferenceRoot) { $PreferenceRoot = $script:InstallerRoot }
$script:PlayKitLanguage = Resolve-PlayKitLanguage (Join-Path $PreferenceRoot 'portable_config\user\data\language.txt')
$script:PlayKitColumn = @{en=0; 'zh-Hans'=1; 'zh-Hant'=2; ja=3}[$script:PlayKitLanguage]
$script:UninstallLinks = @('Uninstall mpv PlayKit.lnk','卸载 mpv PlayKit.lnk','解除安裝 mpv PlayKit.lnk','mpv PlayKit のアンインストール.lnk')
$script:InstallerText = Read-PlayKitCatalog (Join-Path $script:InstallerRoot 'portable_config\playkit\installer.json')
$script:InstallerFallback = Read-PlayKitCatalog (Join-Path $script:InstallerRoot 'portable_config\playkit\en\installer.json')

# Both catalogs can be absent when the archive was extracted incompletely.
$script:StartupErrors = @{
    missing_mpv = 'Cannot find mpv.exe in {0}. Extract the complete package and try again.'
    missing_console = 'Cannot find mpv.com in {0}. Extract the complete package and try again.'
    missing_config = 'Cannot find portable_config in {0}. Extract the complete package and try again.'
    missing_helper = 'Cannot find updater\playkit-updater.exe in {0}. Extract the complete package and try again.'
    umpv_missing = 'Cannot find umpv.exe at {0}. Check the installation folder or extract the complete package.'
    unique = 'Choose a separate destination folder for a copy installation.'
    close_first = 'Close mpv PlayKit before installing.'
    install_failed = 'mpv PlayKit setup failed'
    failed = 'Installation failed.'
}

function Get-PlayKitText([string]$Key, [switch]$Required) {
    $row = $script:InstallerText.$Key
    $fallback = $script:InstallerFallback.$Key
    $value = $english = $null
    if ($row -is [array]) {
        $value = $row[$script:PlayKitColumn]
        $english = $row[0]
    }
    foreach ($template in @($value, $fallback, $english, $script:StartupErrors[$Key])) {
        if ($template -isnot [string] -or [string]::IsNullOrWhiteSpace($template)) { continue }
        # -f silently drops unused arguments. Require each numbered slot once
        # and reject malformed format specifiers before inserting any path.
        $literal = $template
        for ($i = 0; $i -lt $args.Count; $i++) {
            $slot = "{$i}"
            $position = $literal.IndexOf($slot, [StringComparison]::Ordinal)
            if ($position -lt 0) { break }
            $literal = $literal.Remove($position, $slot.Length)
        }
        if ($i -ne $args.Count -or $literal -match '[{}]') { continue }
        if (-not $args.Count) { return $template }
        try { return $template -f $args }
        catch { }
    }
    $catalog = Join-Path $script:InstallerRoot 'portable_config\playkit\installer.json'
    $message = "Cannot load installer messages from $catalog. Extract the complete package and try again."
    if ($Required) { throw $message }
    return $message
}

# WScript.Shell can reject a TargetPath outside the current ANSI code page.
# Use the wide shell link interface for both creating and inspecting links.
function Initialize-PlayKitShortcut {
    if ('PlayKit.Shortcut' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
namespace PlayKit {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    class ShellLink {}

    // Vtable order from ShObjIdl_core.h, including unused methods.
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int size, IntPtr data, uint flags);
        void GetIDList(out IntPtr id);
        void SetIDList(IntPtr id);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int size);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder dir, int size);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string dir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder args, int size);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
        void GetHotkey(out ushort value);
        void SetHotkey(ushort value);
        void GetShowCmd(out int value);
        void SetShowCmd(int value);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder icon, int size, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string icon, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(IntPtr window, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    public class Shortcut {
        public string TargetPath, Arguments, WorkingDirectory, Description;
        public static void Save(string path, string target, string args, string dir, string icon, string text) {
            var link = (IShellLinkW)new ShellLink();
            try {
                link.SetPath(target);
                link.SetArguments(args);
                link.SetWorkingDirectory(dir);
                link.SetIconLocation(icon, 0);
                link.SetDescription(text);
                ((IPersistFile)link).Save(path, true);
            } finally { Marshal.ReleaseComObject(link); }
        }
        public static Shortcut Read(string path) {
            var link = (IShellLinkW)new ShellLink();
            try {
                ((IPersistFile)link).Load(path, 0);
                var data = new Shortcut();
                var buffer = new StringBuilder(32768);
                link.GetPath(buffer, buffer.Capacity, IntPtr.Zero, 0);
                data.TargetPath = buffer.ToString();
                link.GetArguments(buffer.Clear(), buffer.Capacity);
                data.Arguments = buffer.ToString();
                link.GetWorkingDirectory(buffer.Clear(), buffer.Capacity);
                data.WorkingDirectory = buffer.ToString();
                link.GetDescription(buffer.Clear(), buffer.Capacity);
                data.Description = buffer.ToString();
                return data;
            } finally { Marshal.ReleaseComObject(link); }
        }
    }
}
'@
}

# Check the command before replacing or deleting a localized shortcut. A file
# with the same display name might belong to the user.
function Test-PlayKitShortcut([string]$Path, [string]$Root) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    Initialize-PlayKitShortcut
    try {
        $link = [PlayKit.Shortcut]::Read($Path)
        if ([IO.Path]::GetFileName($Path) -eq 'mpv PlayKit.lnk') {
            return ($link.TargetPath -eq (Join-Path $Root 'mpv.exe') -and -not $link.Arguments)
        }
        $scriptPath = Join-Path $Root 'installer\windows\uninstall.ps1'
        return ([IO.Path]::GetFileName($link.TargetPath) -eq 'powershell.exe' -and
            $link.Arguments -eq "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`"")
    } catch { return $false }
}

if ($MissingPlayer) {
    [Console]::Error.WriteLine((Get-PlayKitText 'missing_console' $script:InstallerRoot))
    exit 1
}
