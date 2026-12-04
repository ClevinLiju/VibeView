@echo off
rem vibeview-mcp: MCP server (stdio) for VibeView. Runs vibeview-mcp.js with VibeView's own executable in Node mode.
rem Installed: <install>\resources\mcp\  ->  <install>\VibeView.exe.  Development: windows\mcp\  ->  windows\node_modules\electron\dist\electron.exe.
setlocal
set ELECTRON_RUN_AS_NODE=1
if exist "%~dp0..\..\VibeView.exe" (
  "%~dp0..\..\VibeView.exe" "%~dp0vibeview-mcp.js" %*
) else if exist "%~dp0..\node_modules\electron\dist\electron.exe" (
  "%~dp0..\node_modules\electron\dist\electron.exe" "%~dp0vibeview-mcp.js" %*
) else (
  node "%~dp0vibeview-mcp.js" %*
)
exit /b %ERRORLEVEL%
