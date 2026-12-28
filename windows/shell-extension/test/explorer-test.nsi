; Compiles explorer.nsh the way electron-builder does (every warning an error) without building the application.
;   makensis -WX -DDLL=<vibeview-explorer.dll> -DOUT=<setup.exe> explorer-test.nsi
; The result registers the handlers like VibeView's installer: registration-test.ps1 runs it on GitHub's computers.
; Never start it on a computer that somebody uses.
Unicode true
!addincludedir "${__FILEDIR__}\.."
!include FileFunc.nsh
!include "explorer.nsh"
Name "explorer-test"
OutFile "${OUT}"
RequestExecutionLevel user
SilentInstall silent
SilentUnInstall silent
InstallDir "$TEMP\vibeview-explorer-test"
Var installMode

!macro _isUpdated _a _b _t _f
  ClearErrors
  ${GetParameters} $R9
  ${GetOptions} $R9 "--updated" $R9
  IfErrors `${_f}` `${_t}`
!macroend
!define isUpdated `"" isUpdated ""`

Section
  SetRegView 64
  StrCpy $installMode "CurrentUser"
  SetOutPath "$INSTDIR\resources\explorer"
  File "/oname=vibeview-explorer.dll" "${DLL}"
  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  !insertmacro customInstall
SectionEnd

Section "Uninstall"
  SetRegView 64
  StrCpy $installMode "CurrentUser"
  !insertmacro customUnInstall
  SetOutPath $TEMP
  RMDir /r "$INSTDIR"
SectionEnd
