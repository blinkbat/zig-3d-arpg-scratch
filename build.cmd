@echo off
setlocal
call "%~dp0_zig.cmd"
pushd "%~dp0"
"%ZIG%" build %*
set "result=%errorlevel%"
popd
exit /b %result%
