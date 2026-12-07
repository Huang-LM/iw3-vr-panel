@echo off
rem Closes every iw3 3D viewer window gracefully (same as clicking its close button).
powershell -NoProfile -Command "Add-Type -Name U -Namespace W -MemberDefinition '[DllImport(\"user32.dll\")] public static extern bool PostMessage(System.IntPtr h, uint m, System.IntPtr w, System.IntPtr l);'; Get-Process python -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'iw3-desktop: Local Viewer' } | ForEach-Object { [W.U]::PostMessage($_.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }"
