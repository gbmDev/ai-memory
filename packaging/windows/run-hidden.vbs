' Hidden launcher for ai-memory scheduled tasks.
' An interactive scheduled task that calls cmd.exe directly flashes a console window on every
' run; this runs the .cmd with window style 0 and hands its exit code back to Task Scheduler.
' Usage: wscript.exe run-hidden.vbs "<file.cmd>" [arguments...]
Set sh = CreateObject("WScript.Shell")
cmd = """" & WScript.Arguments(0) & """"
For i = 1 To WScript.Arguments.Count - 1
  cmd = cmd & " " & WScript.Arguments(i)
Next
WScript.Quit sh.Run("cmd.exe /c """ & cmd & """", 0, True)
