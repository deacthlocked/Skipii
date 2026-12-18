@echo off
setlocal
set APP_HOME=%~dp0
if defined JAVA_HOME (
  set JAVA_EXE=%JAVA_HOME%\bin\java.exe
) else (
  set JAVA_EXE=java.exe
)
"%JAVA_EXE%" -classpath "%APP_HOME%gradle\wrapper\gradle-wrapper.jar" org.gradle.wrapper.GradleWrapperMain %*
exit /b %ERRORLEVEL%
systemctl --user list-timers --all | grep -E 'NEXT|ha-tv-logrotate'
systemctl --user start ha-tv-logrotate.service
journalctl --user -u ha-tv-logrotate.service -n 20 --no-pager
