# Makes the upload key of GLOW for Google Play, ONCE. The producer runs it himself and types the password himself
# (it never goes through a chat). Nothing here is secret: the key and its password are written OUTSIDE the
# repository (the repository is public), into C:\Users\aigpa\Desktop\shakh\GLOW-keys.
#
#   powershell -ExecutionPolicy Bypass -File C:\Users\aigpa\Desktop\shakh\GLOW-files\GLOW-wt-android\tools\android\make_upload_key.ps1
#
# Writes glow-upload.jks (the key, PKCS12, alias glow-upload, RSA 2048, valid 10000 days) and glow-upload.pass.txt
# (its password, for the build: bob --keystore ... --keystore-pass <that file>), then prints the SHA-1 and SHA-256
# fingerprints (Firebase needs them for Google sign-in later). An existing key is never overwritten.
param(
	[string]$KeysDir = "C:\Users\aigpa\Desktop\shakh\GLOW-keys",
	[string]$KeyTool = "C:\Users\aigpa\Desktop\shakh\GLOW-files\GLOW-tools\jdk25\bin\keytool.exe"
)
$ErrorActionPreference = "Stop"
$jks = Join-Path $KeysDir "glow-upload.jks"
$passFile = Join-Path $KeysDir "glow-upload.pass.txt"

if (Test-Path $jks) {
	Write-Host "Ключ уже есть: $jks" -ForegroundColor Yellow
	Write-Host "Ничего не делаю: старый ключ не трогаю. Если нужен новый, сначала напиши Claude." -ForegroundColor Yellow
	exit 1
}
if (-not (Test-Path $KeyTool)) {
	Write-Host "Не нашёл keytool: $KeyTool" -ForegroundColor Red
	exit 1
}
New-Item -ItemType Directory -Force $KeysDir | Out-Null

function Read-Plain([string]$prompt) {
	$secure = Read-Host $prompt -AsSecureString
	$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
	try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
	finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

Write-Host ""
Write-Host "Ключ для загрузки GLOW в Google Play." -ForegroundColor Cyan
Write-Host "Придумай пароль: от 8 до 40 знаков, только латинские буквы и цифры. Его не видно, когда печатаешь."
Write-Host "Запиши пароль себе (на бумагу или в менеджер паролей). В чат его НЕ отправляй."
Write-Host ""
while ($true) {
	$p1 = Read-Plain "Пароль"
	if ($p1 -notmatch '^[A-Za-z0-9]{8,40}$') {
		Write-Host "Нужно от 8 до 40 знаков, только латинские буквы и цифры. Ещё раз." -ForegroundColor Yellow
		continue
	}
	$p2 = Read-Plain "Повтори пароль"
	if ($p1 -ne $p2) {
		Write-Host "Пароли не совпали. Ещё раз." -ForegroundColor Yellow
		continue
	}
	break
}

# the password file has no line break at the end: bob and keytool read it as it is
[IO.File]::WriteAllText($passFile, $p1)
$p1 = $null; $p2 = $null

# (English messages: the Korean ones of this JDK break `-list -v` with an IllegalFormatConversionException; the -J
# options are quoted, else Windows PowerShell splits them at the dot)
& $KeyTool "-J-Duser.language=en" "-J-Duser.country=US" -genkeypair -keystore $jks -storetype PKCS12 -alias glow-upload -keyalg RSA -keysize 2048 `
	-validity 10000 -dname "CN=GLOW Encore Town" -storepass:file $passFile -keypass:file $passFile
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $jks)) {
	Write-Host "keytool не смог сделать ключ (код $LASTEXITCODE). Сфотографируй это окно и пришли Claude." -ForegroundColor Red
	Remove-Item -Force $passFile -ErrorAction SilentlyContinue
	exit 1
}

Write-Host ""
Write-Host "Готово. Ключ: $jks" -ForegroundColor Green
& $KeyTool "-J-Duser.language=en" "-J-Duser.country=US" -list -v -keystore $jks -storepass:file $passFile | Select-String -Pattern "SHA1:", "SHA256:"
Write-Host ""
Write-Host "ВАЖНО: скопируй всю папку $KeysDir на флешку или в свой Google Диск (личный, не общий)." -ForegroundColor Cyan
Write-Host "Без этого ключа обновления игры в Google Play загрузить нельзя." -ForegroundColor Cyan
