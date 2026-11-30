@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem ============================================================
rem  SNOWRUNNER OP MOD - INSTALADOR
rem  Gera o initial.pak OP a partir do pak do SEU jogo (qualquer
rem  versao), injeta os mods do mod.io e ativa a atualizacao
rem  automatica. Nao precisa ser administrador.
rem ============================================================
title SnowRunner OP Mod - Instalador
cd /d "%~dp0"
if not exist "%~dp0op_mod.ps1" (
    echo ERRO: op_mod.ps1 nao encontrado. Extraia o zip inteiro antes de rodar.
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0op_mod.ps1" -Modo Instalar
echo.
pause
