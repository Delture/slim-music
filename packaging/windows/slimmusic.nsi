; SlimMusic Windows NSIS installer (per-user, no UAC).
; Build with:
;   makensis /DVERSION=<ver> /DPAYLOAD_DIR=<release_dir> /DOUTFILE=<setup_exe> /DICON_PATH=<app_icon.ico> packaging\windows\slimmusic.nsi
Unicode true
RequestExecutionLevel user

!include "MUI2.nsh"
!include "FileFunc.nsh"

!ifndef VERSION
  !error "VERSION is required (pass /DVERSION=<version>)"
!endif
!ifndef PAYLOAD_DIR
  !error "PAYLOAD_DIR is required (pass /DPAYLOAD_DIR=<release_dir>)"
!endif
!ifndef OUTFILE
  !error "OUTFILE is required (pass /DOUTFILE=<setup_exe>)"
!endif
!ifndef ICON_PATH
  !error "ICON_PATH is required (pass /DICON_PATH=<app_icon.ico>)"
!endif

; AppId: dev.slimmusic.app
!define APP_ID "dev.slimmusic.app"

Name "SlimMusic"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\SlimMusic"
InstallDirRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "InstallLocation"

!define MUI_ABORTWARNING
!define MUI_ICON "${ICON_PATH}"
!define MUI_UNICON "${ICON_PATH}"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

Var UpdateMode
Var RestartAfterUpdate
Var WaitPid
Var GateHandle
Var InstallLocation
Var Parameters

!macro WriteUninstallRegistry
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "DisplayName" "SlimMusic"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "DisplayIcon" '"$INSTDIR\slim_music.exe"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "Publisher" "SlimMusic"
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "NoModify" 1
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "NoRepair" 1
!macroend

Function .onInit
  SetShellVarContext current
  SetRegView 64
  StrCpy $UpdateMode "0"
  StrCpy $RestartAfterUpdate "0"
  StrCpy $WaitPid ""
  StrCpy $GateHandle "0"
  StrCpy $InstallLocation ""
  StrCpy $Parameters ""

  ${GetParameters} $Parameters
  ${GetOptions} $Parameters "/UPDATE" $R1
  IfErrors init_normal_mode

  StrCpy $UpdateMode "1"
  SetSilent silent

  ${GetOptions} $Parameters "/R" $R1
  IfErrors init_restart_parsed
  StrCpy $RestartAfterUpdate "1"
init_restart_parsed:

  ${GetOptions} $Parameters "/WAITPID=" $WaitPid
  IfErrors init_invalid_waitpid

  StrLen $R5 $WaitPid
  IntCmp $R5 10 init_pid_length_ok init_pid_length_ok init_invalid_waitpid

init_pid_length_ok:
  StrCpy $R2 0
  StrCpy $R4 0
init_pid_loop:
  StrCpy $R3 $WaitPid 1 $R2
  StrCmp $R3 "" init_pid_digits_end
  StrCmp $R3 "0" init_pid_next_char
  StrCmp $R3 "1" init_pid_nonzero
  StrCmp $R3 "2" init_pid_nonzero
  StrCmp $R3 "3" init_pid_nonzero
  StrCmp $R3 "4" init_pid_nonzero
  StrCmp $R3 "5" init_pid_nonzero
  StrCmp $R3 "6" init_pid_nonzero
  StrCmp $R3 "7" init_pid_nonzero
  StrCmp $R3 "8" init_pid_nonzero
  StrCmp $R3 "9" init_pid_nonzero
  Goto init_invalid_waitpid
init_pid_nonzero:
  StrCpy $R4 "1"
init_pid_next_char:
  IntOp $R2 $R2 + 1
  Goto init_pid_loop
init_pid_digits_end:
  StrCmp $R4 "1" init_pid_valid
  Goto init_invalid_waitpid

init_pid_valid:
  ClearErrors
  ReadRegStr $InstallLocation HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "InstallLocation"
  IfErrors init_invalid_install_location
  StrCpy $R1 $InstallLocation 1 -1
  StrCmp $R1 '\' init_strip_trailing_slash init_install_location_trimmed
init_strip_trailing_slash:
  StrCpy $InstallLocation $InstallLocation -1
init_install_location_trimmed:
  StrCmp $InstallLocation "" init_invalid_install_location
  StrLen $R1 $InstallLocation
  IntCmp $R1 4 init_install_location_len_ok init_invalid_install_location init_install_location_len_ok
init_install_location_len_ok:
  StrCmp $InstallLocation "$PROFILE" init_invalid_install_location
  StrCmp $InstallLocation "$APPDATA" init_invalid_install_location
  StrCmp $InstallLocation "$LOCALAPPDATA" init_invalid_install_location
  StrCmp $InstallLocation "$PROGRAMFILES" init_invalid_install_location
  StrCmp $InstallLocation "$PROGRAMFILES64" init_invalid_install_location
  StrCmp $InstallLocation "$WINDIR" init_invalid_install_location
  StrCmp $InstallLocation "$TEMP" init_invalid_install_location
  IfFileExists "$InstallLocation\*.*" init_check_update_exe init_invalid_install_location
init_check_update_exe:
  IfFileExists "$InstallLocation\slim_music.exe" init_install_location_ok init_invalid_install_location
init_install_location_ok:
  StrCpy $INSTDIR $InstallLocation

  ; Wait for the old process passed by the updater to exit completely.
  ClearErrors
  System::Call 'kernel32::OpenProcess(i 0x00100000, i 0, i $WaitPid) p .r0 ?e'
  Pop $R1
  StrCmp $0 0 init_open_process_failed
  System::Call 'kernel32::WaitForSingleObject(p r0, i 30000) i .r2'
  System::Call 'kernel32::CloseHandle(p r0)'
  StrCmp $2 0 init_process_waited
  MessageBox MB_OK|MB_ICONSTOP "等待 SlimMusic 退出超时，更新已中止。"
  Abort
init_open_process_failed:
  StrCmp $R1 87 init_process_waited
  MessageBox MB_OK|MB_ICONSTOP "无法确认 SlimMusic 已退出（错误码 $R1），更新已中止。"
  Abort
init_process_waited:

  ; Poll until the application's single-instance mutex disappears.
  StrCpy $R4 0
init_wait_mutex_loop:
  System::Call 'kernel32::OpenMutexW(i 0x00100000, i 0, w "Local\dev.slimmusic.app.single-instance") p .r0'
  StrCmp $0 0 init_wait_mutex_ok
  System::Call 'kernel32::CloseHandle(p r0)'
  IntCmp $R4 10000 init_wait_mutex_timeout init_wait_mutex_sleep init_wait_mutex_sleep
init_wait_mutex_sleep:
  Sleep 100
  IntOp $R4 $R4 + 100
  Goto init_wait_mutex_loop
init_wait_mutex_timeout:
  MessageBox MB_OK|MB_ICONSTOP "SlimMusic 仍在运行，无法完成更新。"
  Abort
init_wait_mutex_ok:

  ; Acquire the installer gate mutex and hold it through file copying.
  StrCpy $R4 0
init_gate_loop:
  System::Call 'kernel32::SetLastError(i 0)'
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\dev.slimmusic.app.single-instance") p .r0 ?e'
  Pop $R1
  StrCmp $0 0 init_gate_failed
  StrCmp $R1 183 init_gate_retry
  StrCpy $GateHandle $0
  Goto init_gate_acquired
init_gate_retry:
  System::Call 'kernel32::CloseHandle(p r0)'
  IntCmp $R4 10000 init_gate_timeout init_gate_sleep init_gate_sleep
init_gate_sleep:
  Sleep 100
  IntOp $R4 $R4 + 100
  Goto init_gate_loop
init_gate_timeout:
  MessageBox MB_OK|MB_ICONSTOP "无法获取 SlimMusic 安装锁，更新已中止。"
  Abort
init_gate_failed:
  MessageBox MB_OK|MB_ICONSTOP "无法创建 SlimMusic 安装锁（错误码 $R1），更新已中止。"
  Abort
init_gate_acquired:
  Return

init_normal_mode:
  ; Manual (non-/UPDATE) install: require the running app to be closed first.
  System::Call 'kernel32::OpenMutexW(i 0x00100000, i 0, w "Local\dev.slimmusic.app.single-instance") p .r0'
  StrCmp $0 0 init_done
  System::Call 'kernel32::CloseHandle(p r0)'
  MessageBox MB_OK|MB_ICONSTOP "请先关闭正在运行的 SlimMusic 后重试。"
  Abort
init_done:
  Return

init_invalid_waitpid:
  MessageBox MB_OK|MB_ICONSTOP "更新参数无效：缺少或非法的 /WAITPID 进程 ID，更新已中止。"
  Abort

init_invalid_install_location:
  MessageBox MB_OK|MB_ICONSTOP "无法确定 SlimMusic 的安装位置，更新已中止。"
  Abort
FunctionEnd

Section "-SlimMusic"
  SetOverwrite on
  RMDir /r "$INSTDIR\data\flutter_assets"
  SetOutPath "$INSTDIR"
  ClearErrors
  File /r "${PAYLOAD_DIR}\*.*"
  IfErrors sec_copy_failed
  ClearErrors
  WriteUninstaller "$INSTDIR\uninstall.exe"
  IfErrors sec_copy_failed
  !insertmacro WriteUninstallRegistry
  StrCmp $UpdateMode "1" sec_update_post_copy

  ; Normal interactive installation shortcuts.
  CreateDirectory "$SMPROGRAMS\SlimMusic"
  CreateShortCut "$SMPROGRAMS\SlimMusic\SlimMusic.lnk" "$INSTDIR\slim_music.exe"
  CreateShortCut "$SMPROGRAMS\SlimMusic\Uninstall.lnk" "$INSTDIR\uninstall.exe"
  Goto sec_install_done

sec_update_post_copy:
  System::Call 'kernel32::CloseHandle(p $GateHandle)'
  StrCpy $GateHandle "0"

  ; Confirm no residual single-instance mutex handle remains.
  StrCpy $R4 0
sec_post_copy_poll:
  System::Call 'kernel32::OpenMutexW(i 0x00100000, i 0, w "Local\dev.slimmusic.app.single-instance") p .r0'
  StrCmp $0 0 sec_post_copy_clear
  System::Call 'kernel32::CloseHandle(p r0)'
  IntCmp $R4 10000 sec_post_copy_timeout sec_post_copy_sleep sec_post_copy_sleep
sec_post_copy_sleep:
  Sleep 100
  IntOp $R4 $R4 + 100
  Goto sec_post_copy_poll
sec_post_copy_timeout:
  MessageBox MB_OK|MB_ICONINFORMATION "更新已安装，但未能自动重启，请手动打开 SlimMusic"
  Quit
sec_post_copy_clear:
  StrCmp $RestartAfterUpdate "1" sec_update_restart sec_update_finish
sec_update_restart:
  Exec '"$INSTDIR\slim_music.exe"'
sec_update_finish:
  Quit

sec_copy_failed:
  StrCmp $UpdateMode "1" sec_update_copy_failed
  MessageBox MB_OK|MB_ICONSTOP "安装文件写入失败，请关闭正在运行的程序或检查权限后重试。"
  Abort
sec_update_copy_failed:
  System::Call 'kernel32::CloseHandle(p $GateHandle)'
  StrCpy $GateHandle "0"
  MessageBox MB_OK|MB_ICONSTOP "更新文件写入失败，已中止，未启动新版。"
  Abort
sec_install_done:
SectionEnd

Section "Desktop Shortcut" SEC_DESKTOP
  SetShellVarContext current
  CreateShortCut "$DESKTOP\SlimMusic.lnk" "$INSTDIR\slim_music.exe"
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  SetRegView 64
  ReadRegStr $R0 HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app" "InstallLocation"
  StrCmp $R0 "" un_install_location_ready
  StrCpy $INSTDIR $R0
un_install_location_ready:
  ; Strip trailing backslashes and validate the target directory before any deletion.
un_strip_trailing_slash_loop:
  StrCpy $R1 $INSTDIR 1 -1
  StrCmp $R1 '\' un_strip_trailing_slash_one un_strip_trailing_slash_done
un_strip_trailing_slash_one:
  StrCpy $INSTDIR $INSTDIR -1
  Goto un_strip_trailing_slash_loop
un_strip_trailing_slash_done:
  StrCmp $INSTDIR "" un_install_dir_invalid
  StrLen $R1 $INSTDIR
  IntCmp $R1 4 un_check_protected_dirs un_install_dir_invalid un_check_protected_dirs
un_check_protected_dirs:
  StrCmp $INSTDIR "$PROFILE" un_install_dir_invalid
  StrCmp $INSTDIR "$APPDATA" un_install_dir_invalid
  StrCmp $INSTDIR "$LOCALAPPDATA" un_install_dir_invalid
  StrCmp $INSTDIR "$PROGRAMFILES" un_install_dir_invalid
  StrCmp $INSTDIR "$PROGRAMFILES64" un_install_dir_invalid
  StrCmp $INSTDIR "$WINDIR" un_install_dir_invalid
  StrCmp $INSTDIR "$TEMP" un_install_dir_invalid
  IfFileExists "$INSTDIR\slim_music.exe" un_install_dir_valid
  IfFileExists "$INSTDIR\uninstall.exe" un_install_dir_valid
  Goto un_install_dir_invalid
un_install_dir_invalid:
  MessageBox MB_OK|MB_ICONSTOP "安装目录异常，已中止卸载以避免误删文件。"
  Abort
un_install_dir_valid:
  Delete "$DESKTOP\SlimMusic.lnk"
  Delete "$SMPROGRAMS\SlimMusic\SlimMusic.lnk"
  Delete "$SMPROGRAMS\SlimMusic\Uninstall.lnk"
  RMDir "$SMPROGRAMS\SlimMusic"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app"
  ; Only remove the installation directory; %APPDATA%\dev.slimmusic.app is never touched.
  RMDir /r "$INSTDIR"
SectionEnd

Function un.onInit
  SetShellVarContext current
  SetRegView 64
  System::Call 'kernel32::OpenMutexW(i 0x00100000, i 0, w "Local\dev.slimmusic.app.single-instance") p .r0'
  StrCmp $0 0 un_init_done
  System::Call 'kernel32::CloseHandle(p r0)'
  MessageBox MB_OK|MB_ICONSTOP "请先关闭正在运行的 SlimMusic 后重试卸载。"
  Abort
un_init_done:
FunctionEnd
