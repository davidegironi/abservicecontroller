@echo off

rem Distribute the last nuget for a solution to selected folders
rem Copyright (c) Davide Gironi, 2015

rem load config
if not exist config.run-nugetdistribute.bat exit
call config.run-nugetdistribute.bat

set ZIP="Tools\7-zip\7za.exe"
set DISTRIBUTIONDIRPATH=%DISTRIBUTIONDIR%packages\Int
set DISTRITBUTEMATH=bin

set NEWESTRELEASE=
set NEWESTRELEASEDIR=
for /f "delims=" %%a in ('dir /b /ad-h /t:c /od "%RELEASEDIR%"') do (
	set NEWESTRELEASEDIR=%%a
)
if not ["%NEWESTRELEASEDIR%"] == [] (
	for /f "tokens=*" %%b in ('dir /b /od "%RELEASEDIR%\%NEWESTRELEASEDIR%\*-%DISTRITBUTEMATH%*.zip"') do (
		set NEWESTRELEASE=%RELEASEDIR%\%NEWESTRELEASEDIR%\%%b
	)
)

if not ["%NEWESTRELEASE%"] == [] (
	echo Latest Release %NEWESTRELEASE%
	%ZIP% e %NEWESTRELEASE% -o%NUGETDIR% -r -y *.nupkg
)

rem exit
