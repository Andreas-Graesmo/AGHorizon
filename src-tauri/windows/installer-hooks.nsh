; Hooks into Tauri's NSIS installer (bundle.windows.nsis.installerHooks in tauri.conf.json).
;
; An update installed from inside AG Horizon ("Restart and install", or the start-up screen) starts this installer
; and then quits. The installer's own check for a running app comes right after this hook, and it failed with
; "Failed to kill AG Horizon" when the app was still in the middle of quitting (Windows won't end a process that is
; already ending). So: wait for the app to be gone by itself first, at most 8 seconds; after that the installer's check
; ends it, or asks, as before.
!macro NSIS_HOOK_PREINSTALL
  Push $R8
  Push $R9
  StrCpy $R9 0
  agh_wait_for_app:
    nsExec::Exec 'cmd /c tasklist /FI "IMAGENAME eq ${MAINBINARYNAME}.exe" /NH | find /I "${MAINBINARYNAME}.exe"'
    Pop $R8
    ; find answers 0 when the app is still running
    StrCmp $R8 "0" 0 agh_app_gone
    IntCmp $R9 40 agh_app_gone 0 agh_app_gone
    Sleep 200
    IntOp $R9 $R9 + 1
    Goto agh_wait_for_app
  agh_app_gone:
  Pop $R9
  Pop $R8
!macroend
