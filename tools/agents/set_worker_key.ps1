# set_worker_key.ps1: the producer saves the API key of a worker account (console.anthropic.com) in the Windows user
# environment, typed into this window only: never in the chat, in a file or in git. tools/agents/worker.sh reads it
# (WORKER_KEY_VAR picks the variable; the first account is WORKER_API_KEY, the second WORKER_API_KEY_2).
#
#   powershell -ExecutionPolicy Bypass -File tools\agents\set_worker_key.ps1 [-Name WORKER_API_KEY_2]
param([string]$Name = 'WORKER_API_KEY_2')
$ErrorActionPreference = 'Stop'

Write-Host ''
Write-Host "Ключ API для второго работника GLOW (переменная $Name)."
Write-Host 'Вставь ключ (он начинается с sk-ant-) правой кнопкой мыши и нажми Enter.'
Write-Host 'Ключ не видно, когда вставляешь: это нормально. В чат его НЕ отправляй.'
Write-Host ''
$sec = Read-Host -AsSecureString 'Ключ'
$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
try { $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
$key = ($key -replace '\s', '')
if ($key -notmatch '^sk-ant-[A-Za-z0-9_\-]{20,}$') {
	Write-Host 'Это не похоже на ключ API (он начинается с sk-ant-). Ничего не сохранено, попробуй ещё раз.' -ForegroundColor Red
	exit 1
}
$had = [Environment]::GetEnvironmentVariable($Name, 'User')
Write-Host 'Сохраняю (это может занять несколько секунд)...'
[Environment]::SetEnvironmentVariable($Name, $key, 'User')
$key = $null
Write-Host ''
if ($had) { Write-Host "Готово: ключ $Name заменён на новый." -ForegroundColor Green } else { Write-Host "Готово: ключ $Name сохранён." -ForegroundColor Green }
Write-Host 'Напиши Claude в чат: «ключ сохранён».'
