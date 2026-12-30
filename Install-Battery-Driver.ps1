# Irbis NB64 / Intel Battery Management package installer
# Installs only when the exact hardware ID declared by the signed INF is present.
$ErrorActionPreference = 'Stop'
$ExpectedHardwareId = 'ACPI\INT33FE'
$PackageRoot = Join-Path $PSScriptRoot 'DriverPackage'
$DataRoot = Join-Path $env:ProgramData 'IrbisNB64BatteryDriver'
$LogFile = Join-Path $DataRoot 'install-log.txt'

New-Item -ItemType Directory -Force -Path $DataRoot | Out-Null

function Write-Log([string]$Message) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}

try {
    Remove-Item -LiteralPath $LogFile -Force -ErrorAction SilentlyContinue
    Write-Log 'Установщик Intel Battery Management для Irbis NB64 запущен.'

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Нет прав администратора. Запустите установщик от имени администратора.'
    }

    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'Этот пакет содержит x64-драйвер и не подходит для 32-разрядной Windows.'
    }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Log ("ОС: {0}; версия {1}; архитектура {2}." -f $os.Caption, $os.Version, $os.OSArchitecture)
    if ([version]$os.Version -lt [version]'10.0') {
        throw 'Требуется Windows 10 или новее.'
    }

    $inf = Join-Path $PackageRoot 'IntelBatteryManagement.inf'
    $sys = Join-Path $PackageRoot 'IntelBatteryManagement.sys'
    $cat = Join-Path $PackageRoot 'IntelBatteryManagement.cat'
    foreach ($file in @($inf, $sys, $cat)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw ('Не найден файл пакета: ' + [IO.Path]::GetFileName($file))
        }
    }

    # The SYS binary is x64. Do not bind it to unrelated controllers.
    $devices = @(Get-CimInstance -ClassName Win32_PnPEntity | Where-Object {
        $_.HardwareID -and (@($_.HardwareID) -contains $ExpectedHardwareId)
    })
    if ($devices.Count -eq 0) {
        Write-Log ("Контроллер {0} не найден. Драйвер не устанавливался." -f $ExpectedHardwareId)
        throw ("Совместимый контроллер {0} не обнаружен. Драйвер не устанавливался. Сначала нужно проверить ИД оборудования NB64." -f $ExpectedHardwareId)
    }

    foreach ($device in $devices) {
        Write-Log ("Найдено совместимое устройство: {0}; InstanceId={1}; Status={2}." -f $device.Name, $device.PNPDeviceID, $device.Status)
    }

    $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe'
    if (-not (Test-Path -LiteralPath $pnputil)) { throw 'В Windows не найден pnputil.exe.' }

    Write-Log 'Добавление подписанного INF-пакета в Driver Store и установка только на совпадающее устройство.'
    $output = & $pnputil /add-driver $inf /install 2>&1
    $pnputilExit = $LASTEXITCODE
    foreach ($line in $output) { Write-Log ([string]$line) }
    Write-Log ("Код завершения pnputil: {0}." -f $pnputilExit)
    if (($pnputilExit -ne 0) -and ($pnputilExit -ne 3010)) {
        throw ("Windows отклонила пакет. Код pnputil: {0}. Подпись и совместимость контролируются Windows." -f $pnputilExit)
    }

    Start-Sleep -Seconds 2
    $after = @(Get-CimInstance -ClassName Win32_PnPEntity | Where-Object {
        $_.HardwareID -and (@($_.HardwareID) -contains $ExpectedHardwareId)
    })
    foreach ($device in $after) {
        Write-Log ("Состояние после установки: {0}; Status={1}; ProblemCode={2}." -f $device.Name, $device.Status, $device.ConfigManagerErrorCode)
    }

    $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($batteries.Count -gt 0) {
        foreach ($battery in $batteries) {
            Write-Log ("Windows сообщает батарею: {0}; заряд={1}%; BatteryStatus={2}." -f $battery.Name, $battery.EstimatedChargeRemaining, $battery.BatteryStatus)
        }
        Write-Log 'Windows возвращает данные батареи. После перезагрузки проверьте значок батареи и параметры питания.'
    }
    else {
        Write-Log 'ПРЕДУПРЕЖДЕНИЕ: Win32_Battery не вернул батарею. Установка пакета не доказывает, что телеметрия заработала.'
    }

    if ($pnputilExit -eq 3010) {
        Write-Log 'Windows сообщила, что требуется перезагрузка.'
        exit 3010
    }

    Write-Log 'Пакет принят Windows. Аппаратная работоспособность подтверждается только наличием корректной батарейной телеметрии на самом ноутбуке.'
    exit 0
}
catch {
    Write-Log ('ОШИБКА: ' + $_.Exception.Message)
    Write-Log 'Принудительная установка и отключение проверки подписи Windows не выполнялись.'
    exit 1
}