#requires -Version 5.1
# Installer-only. Normal player startup does not use PowerShell.
param([switch]$MissingPlayer)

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
$script:PlayKitLanguage = Resolve-PlayKitLanguage (Join-Path $script:InstallerRoot 'portable_config\user\data\language.txt')
$script:PlayKitColumn = @{en=0; 'zh-Hans'=1; 'zh-Hant'=2; ja=3}[$script:PlayKitLanguage]
$script:UninstallLinks = @('Uninstall mpv PlayKit.lnk','卸载 mpv PlayKit.lnk','解除安裝 mpv PlayKit.lnk','mpv PlayKit のアンインストール.lnk')
$script:InstallerText = Read-PlayKitCatalog (Join-Path $script:InstallerRoot 'portable_config\playkit\installer.json')
$script:InstallerFallback = Read-PlayKitCatalog (Join-Path $script:InstallerRoot 'portable_config\playkit\en\installer.json')

function Get-PlayKitText([string]$Key) {
    $row = $script:InstallerText.$Key
    $fallback = $script:InstallerFallback.$Key
    if ($row -is [array]) {
        $value = $row[$script:PlayKitColumn]
        if (-not $fallback) { $fallback = $row[0] }
    } else { $value = $null }
    foreach ($template in @($value, $fallback)) {
        if ($template -isnot [string] -or -not $template) { continue }
        if (-not $args.Count) { return $template }
        try { return $template -f $args }
        catch { }
    }
    return $Key
}

if ($MissingPlayer) {
    [Console]::Error.WriteLine((Get-PlayKitText 'missing_console' $script:InstallerRoot))
    exit 1
}
