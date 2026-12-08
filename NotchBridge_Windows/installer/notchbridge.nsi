; NotchBridge for Windows — 사용자별 설치 프로그램(NSIS 3, 유니코드).
;
; - 관리자 권한 없이 %LOCALAPPDATA%\Programs\NotchBridge 에 설치한다(RequestExecutionLevel user).
; - 방화벽 규칙·서비스·드라이버를 만들지 않는다. 시스템 설정을 바꾸지 않는다(HKCU만).
; - 설치 전 실행 중인 Agent를 끝내고(--quit), 파일 복사가 실패하면 이전 파일로 되돌린다.
; - 제거해도 기본으로 설정·신뢰 기기·기기 신원(%LOCALAPPDATA%\NotchBridge)과 받은 파일은 남긴다.
;
; - 개인용 빌드(-DPROVISION=<사전 설정 JSON>): 지정된 Mac 한 대용 사전 설정을 데이터 폴더(%LOCALAPPDATA%\NotchBridge)에 넣고
;   자동 시작을 기본으로 켠다. Agent가 첫 실행 때 그 파일을 보호 저장소(DPAPI)로 옮기고 지운 뒤 Mac에 자동 등록한다.
;   사전 설정에는 1회용 등록 비밀이 들어 있으므로 설치 기록(install.log)에는 대상 이름만 남긴다.
; - 서명(-DSIGN_SCRIPT=<notchbridge-windows-signing.sh>): 제거 프로그램과 설치 프로그램을 개인용 자체 인증서로 서명한다
;   (Windows 기본 신뢰 아님 — 신뢰된 정식 서명으로 보고하지 않는다).
;
; 빌드(build-windows.sh가 부른다):
;   makensis -DVERSION=0.1.3 -DBUILD=1 -DSRC=<exe 폴더> -DOUTFILE=<출력 exe> [-DPROVISION=<json> -DTARGET_ALIAS=<이름>] [-DSIGN_SCRIPT=<경로>] notchbridge.nsi

Unicode true
SetCompressor /SOLID lzma
; 설치 패키지 무결성: 손상된 설치 파일은 실행 전에 거부한다(건너뛰기 불가).
CRCCheck force
ManifestDPIAware true

!ifndef VERSION
  !error "VERSION 정의 필요"
!endif
!ifndef BUILD
  !error "BUILD 정의 필요"
!endif
!ifndef SRC
  !error "SRC 정의 필요"
!endif
!ifndef OUTFILE
  !error "OUTFILE 정의 필요"
!endif

!ifdef SIGN_SCRIPT
  !uninstfinalize '"${SIGN_SCRIPT}" sign "%1"' = 0
  !finalize '"${SIGN_SCRIPT}" sign "%1"' = 0
!endif
!ifndef TARGET_ALIAS
  !define TARGET_ALIAS "MacBook Pro"
!endif

!define APP "NotchBridge"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\NotchBridge"
!define APP_KEY "Software\NotchBridge"
!define SENDTO_LNK "$SENDTO\NotchBridge로 보내기.lnk"
; B9까지의 이름 — 받는 기기가 Mac 하나로 정해져 있던 때의 이름이다. 업데이트·제거 때 지운다.
!define SENDTO_LNK_OLD "$SENDTO\NotchBridge (Mac으로 보내기).lnk"

Name "NotchBridge for Windows"
Caption "NotchBridge for Windows ${VERSION} (Build ${BUILD}) 설치"
OutFile "${OUTFILE}"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\NotchBridge"
InstallDirRegKey HKCU "${APP_KEY}" "InstallDir"
BrandingText "NotchManager · NotchBridge ${VERSION} B${BUILD}"

VIProductVersion "${VERSION}.${BUILD}"
VIAddVersionKey /LANG=1042 "ProductName" "NotchBridge for Windows"
VIAddVersionKey /LANG=1042 "FileDescription" "NotchBridge for Windows 설치 프로그램"
VIAddVersionKey /LANG=1042 "ProductVersion" "${VERSION} (Build ${BUILD})"
VIAddVersionKey /LANG=1042 "FileVersion" "${VERSION}.${BUILD}"
VIAddVersionKey /LANG=1042 "LegalCopyright" "NotchManager"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "FileFunc.nsh"
!include "x64.nsh"

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\NotchBridge.exe"
!define MUI_FINISHPAGE_RUN_TEXT "NotchBridge 시작"
!define MUI_COMPONENTSPAGE_NODESC
!ifdef PROVISION
  !define MUI_FINISHPAGE_TEXT "NotchBridge가 설치되었습니다.$\r$\n$\r$\n시작하면 ${TARGET_ALIAS}에 자동으로 등록합니다. 처음 한 번은 Mac의 NotchManager 기기 팝오버에서 승인하세요(두 화면의 확인 코드가 같은지 확인).$\r$\n$\r$\nIP 주소·포트·인증서는 입력하지 않아도 됩니다."
!else
  !define MUI_FINISHPAGE_TEXT "NotchBridge가 설치되었습니다.$\r$\n$\r$\n시작한 뒤 창의 '기기'에서 Mac을 등록하세요."
!endif

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "Korean"

Var LogHandle
Var PrevVersion

Function .onInit
  ; 1) Windows 아키텍처 — x64만 지원한다.
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "NotchBridge는 64비트(x64) Windows 10/11에서만 설치할 수 있습니다."
    Abort
  ${EndIf}
  ; 2) 기존 설치 확인(업데이트면 설치 위치와 이전 버전을 이어받는다).
  ReadRegStr $PrevVersion HKCU "${UNINST_KEY}" "DisplayVersion"
FunctionEnd

!macro Log text
  ${If} $LogHandle != ""
    FileWriteUTF16LE $LogHandle "${text}$\r$\n"
  ${EndIf}
  DetailPrint "${text}"
!macroend

; 이전 파일을 .bak으로 옮긴다(복사 실패 시 되돌리기용).
!macro Backup name
  ${If} ${FileExists} "$INSTDIR\${name}"
    Delete "$INSTDIR\${name}.bak"
    Rename "$INSTDIR\${name}" "$INSTDIR\${name}.bak"
  ${EndIf}
!macroend

!macro Restore name
  ${If} ${FileExists} "$INSTDIR\${name}.bak"
    Delete "$INSTDIR\${name}"
    Rename "$INSTDIR\${name}.bak" "$INSTDIR\${name}"
  ${EndIf}
!macroend

Section "NotchBridge (필수)" SecMain
  SectionIn RO
  SetOutPath "$INSTDIR"
  FileOpen $LogHandle "$INSTDIR\install.log" w
  ${If} $LogHandle != ""
    FileWriteWord $LogHandle 0xFEFF
  ${EndIf}
  !insertmacro Log "NotchBridge ${VERSION} B${BUILD} 설치 → $INSTDIR"
  ${If} $PrevVersion != ""
    !insertmacro Log "기존 설치 발견: $PrevVersion — 업데이트(설정·신뢰·기기 신원은 그대로)"
  ${EndIf}

  ; 1) 실행 중인 Agent 끝내기 — 새 실행 파일로 요청한다(이전 버전이 없어도 동작, 데이터 폴더 기준).
  InitPluginsDir
  File "/oname=$PLUGINSDIR\nb-quit.exe" "${SRC}\NotchBridge.exe"
  ExecWait '"$PLUGINSDIR\nb-quit.exe" --quit' $0
  Sleep 1000 ; 열린 창 프로세스가 닫힐 시간
  !insertmacro Log "실행 중인 Agent 종료 요청: 결과 $0"

  ; 2) 이전 파일 보관 → 새 파일 복사 → 실패하면 되돌린다
  ClearErrors
  !insertmacro Backup "NotchBridge.exe"
  !insertmacro Backup "notchbridge-cli.exe"
  ${If} ${Errors}
    !insertmacro Log "이전 파일을 옮기지 못했습니다(사용 중) — 설치 중단"
    !insertmacro Restore "NotchBridge.exe"
    !insertmacro Restore "notchbridge-cli.exe"
    FileClose $LogHandle
    MessageBox MB_ICONSTOP "NotchBridge 파일이 사용 중이라 바꿀 수 없습니다. 트레이의 NotchBridge를 종료한 뒤 다시 설치하세요."
    Abort
  ${EndIf}
  SetOverwrite on
  ClearErrors
  File "${SRC}\NotchBridge.exe"
  File "${SRC}\notchbridge-cli.exe"
  File "/oname=README.md" "${SRC}\README.md"
  ; 확장 모니터용 가상 디스플레이 드라이버(남이 만든 것, MIT) — 파일만 둔다. 설치는 사용자가 앱의 설정 화면에서 고른다(관리자 권한).
  SetOutPath "$INSTDIR\vdd"
  File "${SRC}\vdd\MttVDD.inf"
  File "${SRC}\vdd\MttVDD.dll"
  File "${SRC}\vdd\MttVDD.cat"
  File "${SRC}\vdd\vdd_settings.xml"
  File "${SRC}\vdd\LICENSE.txt"
  File "${SRC}\vdd\README.md"
  SetOutPath "$INSTDIR"
  ${If} ${Errors}
    !insertmacro Log "파일 복사 실패 — 이전 버전으로 되돌림"
    !insertmacro Restore "NotchBridge.exe"
    !insertmacro Restore "notchbridge-cli.exe"
    FileClose $LogHandle
    MessageBox MB_ICONSTOP "파일을 복사하지 못해 이전 상태로 되돌렸습니다. 디스크 공간·권한을 확인하세요(install.log)."
    Abort
  ${EndIf}
  Delete "$INSTDIR\NotchBridge.exe.bak"
  Delete "$INSTDIR\notchbridge-cli.exe.bak"
  !insertmacro Log "파일 복사 완료"

!ifdef PROVISION
  ; 개인용 사전 설정 — 데이터 폴더에 둔다(Agent가 읽자마자 보호 저장소로 옮기고 지운다). 비밀은 기록하지 않는다.
  CreateDirectory "$LOCALAPPDATA\NotchBridge"
  SetOutPath "$LOCALAPPDATA\NotchBridge"
  ClearErrors
  File "/oname=provisioning.json" "${PROVISION}"
  ${If} ${Errors}
    !insertmacro Log "사전 설정을 쓰지 못했습니다 — 자동 등록 없이 설치를 계속합니다"
  ${Else}
    !insertmacro Log "개인용 사전 설정 설치(지정된 Mac: ${TARGET_ALIAS})"
  ${EndIf}
  SetOutPath "$INSTDIR"
!endif

  ; 3) 제거 정보(현재 사용자)
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKCU "${APP_KEY}" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "NotchBridge for Windows"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION} (Build ${BUILD})"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "NotchManager"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\NotchBridge.exe"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $1 $2 $3
  WriteRegDWORD HKCU "${UNINST_KEY}" "EstimatedSize" $1
  !insertmacro Log "제거 정보 기록(HKCU)"
SectionEnd

Section "시작 메뉴 바로 가기" SecStartMenu
  CreateShortcut "$SMPROGRAMS\NotchBridge.lnk" "$INSTDIR\NotchBridge.exe" "" "$INSTDIR\NotchBridge.exe" 0 SW_SHOWNORMAL "" "Mac과 파일 주고받기"
  !insertmacro Log "시작 메뉴 바로 가기"
SectionEnd

Section "탐색기 '보내기' 메뉴에 추가" SecSendTo
  Delete "${SENDTO_LNK_OLD}"
  CreateShortcut "${SENDTO_LNK}" "$INSTDIR\NotchBridge.exe" "--send" "$INSTDIR\NotchBridge.exe" 0 SW_SHOWNORMAL "" "선택한 파일을 보낼 기기를 골라 보냅니다(복사)"
  !insertmacro Log "보내기(Send To) 바로 가기"
SectionEnd

!ifdef PROVISION
Section "Windows에 로그인할 때 자동 시작" SecAutostart
!else
Section /o "Windows에 로그인할 때 자동 시작" SecAutostart
!endif
  ExecWait '"$INSTDIR\NotchBridge.exe" --set-autostart on' $0
  !insertmacro Log "자동 시작 켜기: 결과 $0"
SectionEnd

Section /o "바탕 화면 바로 가기" SecDesktop
  CreateShortcut "$DESKTOP\NotchBridge.lnk" "$INSTDIR\NotchBridge.exe"
  !insertmacro Log "바탕 화면 바로 가기"
SectionEnd

Section "-finish"
  !insertmacro Log "설치 완료"
  FileClose $LogHandle
SectionEnd

Section "Uninstall"
  ; 실행 중인 Agent를 끝내고 자동 시작을 끈 뒤 파일을 지운다.
  ${If} ${FileExists} "$INSTDIR\NotchBridge.exe"
    ExecWait '"$INSTDIR\NotchBridge.exe" --quit'
    ExecWait '"$INSTDIR\NotchBridge.exe" --set-autostart off'
  ${EndIf}
  Delete "$INSTDIR\NotchBridge.exe"
  Delete "$INSTDIR\notchbridge-cli.exe"
  Delete "$INSTDIR\README.md"
  ; 드라이버 파일만 지운다. 설치한 드라이버 자체는 앱의 설정 화면(또는 장치 관리자)에서 제거한다 — 제거 프로그램은 관리자 권한이 없다.
  Delete "$INSTDIR\vdd\MttVDD.inf"
  Delete "$INSTDIR\vdd\MttVDD.dll"
  Delete "$INSTDIR\vdd\MttVDD.cat"
  Delete "$INSTDIR\vdd\vdd_settings.xml"
  Delete "$INSTDIR\vdd\LICENSE.txt"
  Delete "$INSTDIR\vdd\README.md"
  RMDir "$INSTDIR\vdd"
  Delete "$INSTDIR\install.log"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\NotchBridge.lnk"
  Delete "${SENDTO_LNK}"
  Delete "${SENDTO_LNK_OLD}"
  Delete "$DESKTOP\NotchBridge.lnk"
  DeleteRegKey HKCU "${UNINST_KEY}"
  ; 알림 식별자와 notchbridge: 주소 처리기(Agent가 사용자 계정에 등록한 것, v0.1.3 B11)
  DeleteRegKey HKCU "Software\Classes\AppUserModelId\NixusLab.NotchBridge"
  DeleteRegKey HKCU "Software\Classes\notchbridge"
  DeleteRegKey HKCU "${APP_KEY}"

  ; 아직 Agent가 읽지 않은 사전 설정 파일(1회용 등록 비밀)은 남기지 않는다.
  Delete "$LOCALAPPDATA\NotchBridge\provisioning.json"
  ; 설정·신뢰 기기·기기 신원은 기본으로 남긴다(다시 설치하면 이어서 씀). 받은 파일은 절대 지우지 않는다.
  ${IfNot} ${Silent}
    MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "설정·신뢰한 Mac 목록·이 PC의 기기 신원도 지울까요?$\r$\n(받은 파일은 지우지 않습니다. 지우면 Mac에서 다시 등록해야 합니다.)" IDNO keep
    RMDir /r "$LOCALAPPDATA\NotchBridge"
    keep:
  ${EndIf}
SectionEnd
