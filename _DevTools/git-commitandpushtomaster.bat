@echo off

rem Commit all changes and push to master
rem Copyright (c) Davide Gironi, 2015

setlocal

set "REPO_DIR=%~dp0.."
pushd "%REPO_DIR%" >nul
if errorlevel 1 (
    echo ERROR: Cannot enter repository directory: "%REPO_DIR%"
    exit /b 1
)

for /f "delims=" %%B in ('git branch --show-current') do set "CURRENT_BRANCH=%%B"
if /I not "%CURRENT_BRANCH%"=="master" (
    echo ERROR: Current branch is "%CURRENT_BRANCH%", not master. No commit or push was done.
    set "RESULT=1"
    goto cleanup
)

git add -A
if errorlevel 1 goto failed

git diff --cached --quiet
if errorlevel 2 goto failed
if errorlevel 1 goto commit
echo No changes to commit.
goto push

:commit
set "COMMIT_MESSAGE=%~1"
if not defined COMMIT_MESSAGE set "COMMIT_MESSAGE=Update repository"
git commit -m "%COMMIT_MESSAGE%"
if errorlevel 1 goto failed

:push
git push origin master
if errorlevel 1 goto failed

echo Pushed master successfully.
set "RESULT=0"
goto cleanup

:failed
set "RESULT=%ERRORLEVEL%"
if "%RESULT%"=="0" set "RESULT=1"
echo ERROR: Commit or push failed.
:cleanup
popd
exit /b %RESULT%
