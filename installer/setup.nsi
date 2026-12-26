Target amd64-unicode
!include MUI2.nsh
Name "Koroarch 0.4.0"
OutFile "Koroarch-0.4.0-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\Koroarch"
RequestExecutionLevel user
SetCompressor /SOLID lzma
!define MUI_ICON "..\app\icon.ico"
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Open Koroarch"
!define MUI_FINISHPAGE_RUN_FUNCTION Open
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
Function Open
  ExecShell "" "$INSTDIR\Koroarch.exe"
FunctionEnd
Section
  SetOutPath "$INSTDIR"
  File "${EXE}"
  File "README.txt"
  CreateShortcut "$SMPROGRAMS\Koroarch.lnk" "$INSTDIR\Koroarch.exe"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  !define K "Software\Microsoft\Windows\CurrentVersion\Uninstall\Koroarch"
  WriteRegStr HKCU "${K}" "DisplayName" "Koroarch"
  WriteRegStr HKCU "${K}" "DisplayVersion" "0.4.0"
  WriteRegStr HKCU "${K}" "DisplayIcon" "$INSTDIR\Koroarch.exe"
  WriteRegStr HKCU "${K}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${K}" "NoModify" 1
  WriteRegDWORD HKCU "${K}" "NoRepair" 1
SectionEnd
; Removes only the program. Arch, your clips and your decisions file stay.
Section Uninstall
  Delete "$INSTDIR\Koroarch.exe"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall.exe"
  Delete "$SMPROGRAMS\Koroarch.lnk"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Koroarch"
SectionEnd
