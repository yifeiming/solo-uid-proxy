' Launch a PowerShell script completely hidden (zero console window flash).
Dim shell, args, i, cmd
Set shell = CreateObject("WScript.Shell")
cmd = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass"
For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " """ & Replace(WScript.Arguments(i), """", """""") & """"
Next
shell.Run cmd, 0, False
