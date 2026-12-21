# Check a built visideck.exe before it is packaged:
#
#   tests/packaging/windows_exe_check.ps1 -Exe build/visideck.exe
#
# - its PE subsystem is WINDOWS_GUI (2), so no console window opens beside it;
# - it carries icon group 1 with every image of packaging/windows/visideck.ico,
#   which Explorer, the taskbar and the title bar show.
param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [string]$Ico = (Join-Path $PSScriptRoot '..\..\packaging\windows\visideck.ico')
)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$Ico = (Resolve-Path $Ico).Path

$bytes = [IO.File]::ReadAllBytes($Exe)
$pe = [BitConverter]::ToInt32($bytes, 0x3C)
if ([Text.Encoding]::ASCII.GetString($bytes, $pe, 4) -ne "PE`0`0") { throw "$Exe is not a PE file" }
# Subsystem is at offset 68 of the optional header in PE32 and PE32+ alike.
$subsystem = [BitConverter]::ToUInt16($bytes, $pe + 24 + 68)
if ($subsystem -ne 2) { throw "$Exe has subsystem $subsystem; want 2 (WINDOWS_GUI)" }
Write-Host "subsystem: WINDOWS_GUI"

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class VisiDeckRes {
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  public static extern IntPtr LoadLibraryExW(string path, IntPtr file, uint flags);
  [DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr module);
  [DllImport("kernel32.dll")] public static extern IntPtr FindResourceW(IntPtr module, IntPtr name, IntPtr type);
  [DllImport("kernel32.dll")] public static extern IntPtr LoadResource(IntPtr module, IntPtr res);
  [DllImport("kernel32.dll")] public static extern IntPtr LockResource(IntPtr data);
  [DllImport("kernel32.dll")] public static extern uint SizeofResource(IntPtr module, IntPtr res);
}
'@
$LOAD_LIBRARY_AS_DATAFILE = 0x2
$LOAD_LIBRARY_AS_IMAGE_RESOURCE = 0x20
$RT_GROUP_ICON = [IntPtr]14
$module = [VisiDeckRes]::LoadLibraryExW($Exe, [IntPtr]::Zero, $LOAD_LIBRARY_AS_DATAFILE -bor $LOAD_LIBRARY_AS_IMAGE_RESOURCE)
if ($module -eq [IntPtr]::Zero) { throw "cannot load $Exe as a resource file" }
try {
  $res = [VisiDeckRes]::FindResourceW($module, [IntPtr]1, $RT_GROUP_ICON)
  if ($res -eq [IntPtr]::Zero) { throw "$Exe has no icon group 1" }
  $size = [VisiDeckRes]::SizeofResource($module, $res)
  $ptr = [VisiDeckRes]::LockResource([VisiDeckRes]::LoadResource($module, $res))
  $group = New-Object byte[] $size
  [Runtime.InteropServices.Marshal]::Copy($ptr, $group, 0, $size)
  $count = [BitConverter]::ToUInt16($group, 4)
} finally {
  [void][VisiDeckRes]::FreeLibrary($module)
}
$want = [BitConverter]::ToUInt16([IO.File]::ReadAllBytes($Ico), 4)
if ($count -ne $want) { throw "icon group 1 has $count images; visideck.ico has $want" }
Write-Host "icon: group 1 with $count images, as visideck.ico"
