@echo off
chcp 65001 >nul
title 领鹏智能 Blockly 程序抢救
cd /d "%~dp0"
echo ==================================================
echo   领鹏智能 Blockly 程序抢救脚本
echo ==================================================
echo 用法：先在卡住的编程页面按 F12 打开 DevTools，
echo 在 Console 里执行 copy(Blockly.Xml.domToText(Code.workspace))
echo 再运行本脚本，会自动把剪贴板里的程序写回 main.xml。
echo --------------------------------------------------
powershell -NoProfile -Command "$root = if (Test-Path 'config\server') { (Get-Location).Path } elseif (Test-Path (Join-Path $env:LOCALAPPDATA 'Lingpeng\LPRobot\config\server')) { Join-Path $env:LOCALAPPDATA 'Lingpeng\LPRobot' } else { (Get-Location).Path }; $srv = Join-Path $root 'config\server'; $main = Join-Path $srv 'main.xml'; if (Test-Path $main) { Write-Host ('[当前 main.xml 最后保存时间] ' + (Get-Item $main).LastWriteTime) } else { Write-Host '[提示] 未找到 main.xml：' $srv }; $clip = Get-Clipboard -Raw; if ($clip -and $clip.TrimStart() -match '^<\?xml|^<xml') { $ts = Get-Date -Format 'yyyyMMdd_HHmmss'; $bak = Join-Path $srv ('rescue_backup_' + $ts); New-Item -ItemType Directory -Path $bak -Force | Out-Null; if (Test-Path $main) { Copy-Item $main (Join-Path $bak 'main_before_rescue.xml') -Force }; $rp4 = Join-Path $srv 'main.rp4'; if (Test-Path $rp4) { Copy-Item $rp4 (Join-Path $bak 'main_before_rescue.rp4') -Force }; [System.IO.File]::WriteAllText($main, $clip, (New-Object System.Text.UTF8Encoding($false))); Write-Host ''; Write-Host '[成功] 剪贴板中的 Blockly 程序已写入:'; Write-Host ('  ' + $main); Write-Host ('  原文件已备份到: ' + $bak); Write-Host ''; Write-Host '[下一步] 在任务管理器结束「领鹏智能」，重新打开程序即可载入本次内容。' } else { Write-Host ''; Write-Host '[未检测到 Blockly XML]'; Write-Host '剪贴板里不是程序内容。请在卡住的编程页面：'; Write-Host '  1. 按 F12 打开 DevTools（或 Ctrl+Shift+I），切到 Console 标签'; Write-Host '  2. 执行: copy(Blockly.Xml.domToText(Code.workspace))'; Write-Host '  3. 再重新双击本脚本。' }"
echo.
pause
