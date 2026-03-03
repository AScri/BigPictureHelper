Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

' Get folder where this VBS file is located
scriptFolder = fso.GetParentFolderName(WScript.ScriptFullName)

' Navigate to root (parent of config)
rootFolder = fso.GetParentFolderName(scriptFolder)

' Build path to PS1 file in root
ps1Path = rootFolder & "\BigPictureHelper.ps1"

' Run the PS1 file
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1Path & """ -Detached", 0, False