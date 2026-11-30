@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem ============================================================
rem  SNOWRUNNER OP MOD - ATUALIZAR
rem  Refaz o initial.pak OP depois que a Steam atualizar o jogo.
rem  Com a atualizacao automatica ativa, isso ja acontece sozinho
rem  ao abrir o jogo pela Steam.
rem ============================================================
title SnowRunner OP Mod - Atualizar
cd /d "%~dp0"
if not exist "%~dp0op_mod.ps1" (
    echo ERRO: op_mod.ps1 nao encontrado. Extraia o zip inteiro antes de rodar.
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0op_mod.ps1" -Modo Auto
echo.
pause
