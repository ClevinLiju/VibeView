; Pictures of molecule files in File Explorer: registers vibeview-explorer.dll for the current user when VibeView is
; installed, and takes every trace away when it is uninstalled. Included by electron-builder (package.json, nsis.include).
;
; - Only HKEY_CURRENT_USER is written, so no administrator is needed. An installation for all users is left alone.
; - A file type that already has a thumbnail or preview handler, of Windows or of another program, keeps it.
; - The DLL is used from a folder of its own, outside the program folder. Explorer's helper processes can have it open
;   while VibeView is updated: a loaded DLL cannot be overwritten, but it can be renamed.
; - .log, .out, .inp, .com and .txt are never registered: the text preview of Windows stays.

!include LogicLib.nsh

!define VV_THUMBNAIL "{BC268142-F0C0-4376-9D93-9E3B9DBE701D}"      ; also in src\extension.h
!define VV_PREVIEW "{B07FA4F7-021B-4B7E-87A9-604525818DC0}"
!define VV_THUMBNAIL_KEY "{E357FCCD-A995-4576-B01F-234630154E96}"  ; IThumbnailProvider
!define VV_PREVIEW_KEY "{8895b1c6-b41f-4c1c-a562-0d564250836f}"    ; IPreviewHandler
!define VV_IMAGE_KEY "{BB2E617C-0920-11d1-9A0B-00C04FC2D6C1}"      ; IExtractImage, thumbnails of older programs
!define VV_PREVHOST "{6d2b5079-2f0b-48dd-ab7f-97cec514d30b}"       ; Windows' 64-bit host for preview handlers
!define VV_HANDLERS "Software\Microsoft\Windows\CurrentVersion\PreviewHandlers"
!define VV_FOLDER "$LOCALAPPDATA\VibeView\Explorer"
!define VV_DLL "vibeview-explorer.dll"

!macro vvEachExtension DO
  !insertmacro ${DO} ".xyz"
  !insertmacro ${DO} ".pdb"
  !insertmacro ${DO} ".ent"
  !insertmacro ${DO} ".pdbqt"
  !insertmacro ${DO} ".cif"
  !insertmacro ${DO} ".mmcif"
  !insertmacro ${DO} ".mol"
  !insertmacro ${DO} ".sdf"
  !insertmacro ${DO} ".mol2"
  !insertmacro ${DO} ".cml"
  !insertmacro ${DO} ".gjf"
  !insertmacro ${DO} ".cube"
  !insertmacro ${DO} ".cub"
  !insertmacro ${DO} ".molden"
  !insertmacro ${DO} ".fchk"
  !insertmacro ${DO} ".fch"
  !insertmacro ${DO} ".wfn"
  !insertmacro ${DO} ".wfx"
  !insertmacro ${DO} ".gro"
  !insertmacro ${DO} ".vasp"
  !insertmacro ${DO} ".vibeview"
!macroend

; $0 becomes "taken" when the class CLASS has a handler for KEY.
!macro vvLook CLASS KEY
  ReadRegStr $1 HKCR "${CLASS}\shellex\${KEY}" ""
  ${If} $1 != ""
    StrCpy $0 "taken"
  ${EndIf}
!macroend

; Whether something handles KEY for EXT: under the extension itself, its general class, its program, or the program the
; user chose.
!macro vvLookEverywhere EXT KEY
  !insertmacro vvLook "${EXT}" "${KEY}"
  !insertmacro vvLook "SystemFileAssociations\${EXT}" "${KEY}"
  ReadRegStr $2 HKCR "${EXT}" ""
  ${If} $2 != ""
    !insertmacro vvLook "$2" "${KEY}"
  ${EndIf}
  ReadRegStr $2 HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\${EXT}\UserChoice" "ProgId"
  ${If} $2 != ""
    !insertmacro vvLook "$2" "${KEY}"
  ${EndIf}
!macroend

!macro vvTake EXT
  StrCpy $0 ""
  !insertmacro vvLookEverywhere "${EXT}" "${VV_THUMBNAIL_KEY}"
  !insertmacro vvLookEverywhere "${EXT}" "${VV_IMAGE_KEY}"
  ${If} $0 == ""
    WriteRegStr HKCU "Software\Classes\${EXT}\shellex\${VV_THUMBNAIL_KEY}" "" "${VV_THUMBNAIL}"
  ${EndIf}
  StrCpy $0 ""
  !insertmacro vvLookEverywhere "${EXT}" "${VV_PREVIEW_KEY}"
  ${If} $0 == ""
    WriteRegStr HKCU "Software\Classes\${EXT}\shellex\${VV_PREVIEW_KEY}" "" "${VV_PREVIEW}"
  ${EndIf}
!macroend

; Deletes a key of HKCU that has neither values nor subkeys. (DeleteRegKey /ifempty does not look at the values.)
!macro vvDropEmpty KEY
  ClearErrors
  EnumRegValue $1 HKCU "${KEY}" 0
  ${If} ${Errors}
    EnumRegKey $1 HKCU "${KEY}" 0
    ${If} $1 == ""
      DeleteRegKey /ifempty HKCU "${KEY}"
    ${EndIf}
  ${EndIf}
  ClearErrors
!macroend

!macro vvGiveBack EXT
  ReadRegStr $1 HKCU "Software\Classes\${EXT}\shellex\${VV_THUMBNAIL_KEY}" ""
  ${If} $1 == "${VV_THUMBNAIL}"
    DeleteRegKey HKCU "Software\Classes\${EXT}\shellex\${VV_THUMBNAIL_KEY}"
  ${EndIf}
  ReadRegStr $1 HKCU "Software\Classes\${EXT}\shellex\${VV_PREVIEW_KEY}" ""
  ${If} $1 == "${VV_PREVIEW}"
    DeleteRegKey HKCU "Software\Classes\${EXT}\shellex\${VV_PREVIEW_KEY}"
  ${EndIf}
  !insertmacro vvDropEmpty "Software\Classes\${EXT}\shellex"
  !insertmacro vvDropEmpty "Software\Classes\${EXT}"
!macroend

!macro vvUnregister
  !insertmacro vvEachExtension vvGiveBack
  DeleteRegKey HKCU "Software\Classes\CLSID\${VV_THUMBNAIL}"
  DeleteRegKey HKCU "Software\Classes\CLSID\${VV_PREVIEW}"
  DeleteRegValue HKCU "${VV_HANDLERS}" "${VV_PREVIEW}"
!macroend

!macro vvTellExplorer
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, p 0, p 0)'      ; SHCNE_ASSOCCHANGED
!macroend

; Moves the DLL out of the way when it cannot be deleted because it is loaded. TO: a folder on the same disk.
!macro vvClear TO
  Delete "${VV_FOLDER}\*.old"
  ClearErrors
  Delete "${VV_FOLDER}\${VV_DLL}"
  ${If} ${Errors}
    System::Call 'kernel32::GetTickCount() i .r1'
    ClearErrors
    Rename "${VV_FOLDER}\${VV_DLL}" "${TO}\vibeview-explorer-$1.old"
  ${EndIf}
  ClearErrors
!macroend

!macro customInstall
  ${If} $installMode != "all"
    Push $0
    Push $1
    Push $2
    !insertmacro vvUnregister
    ${If} ${FileExists} "$INSTDIR\resources\explorer\${VV_DLL}"
      CreateDirectory "${VV_FOLDER}"
      !insertmacro vvClear "${VV_FOLDER}"
      CopyFiles /SILENT "$INSTDIR\resources\explorer\${VV_DLL}" "${VV_FOLDER}\${VV_DLL}"
    ${EndIf}
    ${If} ${FileExists} "${VV_FOLDER}\${VV_DLL}"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_THUMBNAIL}" "" "VibeView molecule thumbnails"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_THUMBNAIL}\InprocServer32" "" "${VV_FOLDER}\${VV_DLL}"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_THUMBNAIL}\InprocServer32" "ThreadingModel" "Apartment"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_PREVIEW}" "" "VibeView molecule preview"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_PREVIEW}" "AppID" "${VV_PREVHOST}"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_PREVIEW}\InprocServer32" "" "${VV_FOLDER}\${VV_DLL}"
      WriteRegStr HKCU "Software\Classes\CLSID\${VV_PREVIEW}\InprocServer32" "ThreadingModel" "Apartment"
      WriteRegStr HKCU "${VV_HANDLERS}" "${VV_PREVIEW}" "VibeView molecule preview"
      !insertmacro vvEachExtension vvTake
    ${EndIf}
    !insertmacro vvTellExplorer
    ClearErrors
    Pop $2
    Pop $1
    Pop $0
  ${EndIf}
!macroend

!macro customUnInstall
  ${If} $installMode != "all"
    Push $0
    Push $1
    !insertmacro vvUnregister
    !insertmacro vvTellExplorer
    ${IfNot} ${isUpdated}                            ; an update brings the new DLL and registers it again
      DeleteRegValue HKCU "Software\VibeView" "ExplorerPictures"
      !insertmacro vvDropEmpty "Software\VibeView"
      ${For} $0 1 5                                  ; Explorer's helper processes let go of it after a moment
        ClearErrors
        Delete "${VV_FOLDER}\${VV_DLL}"
        ${If} ${Errors}
          Sleep 400
        ${Else}
          ${Break}
        ${EndIf}
      ${Next}
      !insertmacro vvClear "$TEMP"
      RMDir "${VV_FOLDER}"                           ; both only when empty
      RMDir "$LOCALAPPDATA\VibeView"
    ${EndIf}
    ClearErrors
    Pop $1
    Pop $0
  ${EndIf}
!macroend
