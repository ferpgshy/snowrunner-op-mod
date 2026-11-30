@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem ============================================================
rem  SNOWRUNNER OP MOD - RESTAURAR
rem  Devolve o initial.pak original (do backup feito na
rem  instalacao), desliga a atualizacao automatica e tira o
rem  atalho da opcao de inicializacao da Steam.
rem ============================================================
title SnowRunner OP Mod - Restaurar
cd /d "%~dp0"
if not exist "%~dp0op_mod.ps1" (
    echo ERRO: op_mod.ps1 nao encontrado. Extraia o zip inteiro antes de rodar.
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0op_mod.ps1" -Modo Restaurar
echo.
pause
