#define ProductName "Irbis NB64 Battery Driver Setup"
#define ProductVersion "1.0.0"

[Setup]
AppId={{9A70CE15-4F60-4E9D-97C7-30E8F7A1C1B4}
AppName={#ProductName}
AppVersion={#ProductVersion}
AppPublisher=Intel OEM package / Irbis NB64 installer
DefaultDirName={autopf}\Irbis NB64 Battery Driver
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
Uninstallable=no
OutputDir=dist
OutputBaseFilename=IRBIS-NB64-Battery-Driver-Setup
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
CloseApplications=no

[Files]
Source: "Install-Battery-Driver.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "payload\intelbatterymanagement.inf"; DestDir: "{app}\DriverPackage"; DestName: "IntelBatteryManagement.inf"; Flags: ignoreversion
Source: "payload\IntelBatteryManagement.sys"; DestDir: "{app}\DriverPackage"; Flags: ignoreversion
Source: "payload\IntelBatteryManagement.cat"; DestDir: "{app}\DriverPackage"; Flags: ignoreversion

[Code]
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
  PowerShellPath: String;
  ScriptPath: String;
  Params: String;
  LogPath: String;
begin
  if CurStep = ssPostInstall then
  begin
    PowerShellPath := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
    ScriptPath := ExpandConstant('{app}\Install-Battery-Driver.ps1');
    LogPath := ExpandConstant('{commonappdata}\IrbisNB64BatteryDriver\install-log.txt');
    Params := '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ScriptPath + '"';

    if not Exec(PowerShellPath, Params, ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ResultCode) then
      RaiseException('Не удалось запустить встроенный установщик PowerShell.');

    if (ResultCode <> 0) and (ResultCode <> 3010) then
      RaiseException('Драйвер не установлен. Проверьте совместимость контроллера и журнал: ' + LogPath);

    if ResultCode = 3010 then
      MsgBox('Пакет принят Windows. Для завершения установки перезагрузите компьютер. Журнал: ' + LogPath, mbInformation, MB_OK)
    else
      MsgBox('Установщик передал драйвер Windows. После завершения проверьте значок батареи. Если батарея не появилась, откройте журнал: ' + LogPath, mbInformation, MB_OK);
  end;
end;