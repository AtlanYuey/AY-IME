; 月影输入法 (AY-IME) for Windows — Inno Setup 6 script.
;
; Build: ISCC /DAppVersion=0.1.0 /DStage=<path to staged files> AYIME.iss
; The stage folder is produced by .github/workflows/windows.yml.
;
; The text-service DLLs are loaded into every running application and cannot
; be overwritten in place. Each version therefore lives in its own folder
; (tsf\<version>\); registration switches to the new folder immediately, open
; programs go on with the new one (TextService::HandOver) and old folders are
; removed once nothing uses them, so updates need no reboot. Only versions up to
; 0.1.42 cannot hand over: programs that have them loaded must be opened again.

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif
#ifndef Stage
  #define Stage "..\..\stage"
#endif
#define AppName "月影输入法"
#define AppNameEn "AY-IME"
#define TsfDir "{app}\tsf\" + AppVersion

[Setup]
AppId={{97B8C5F7-DAAA-47DC-9A4E-903FF4E0CCFB}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=AtlanYuey
AppPublisherURL=https://github.com/AtlanYuey/AY-IME
AppSupportURL=https://github.com/AtlanYuey/AY-IME/issues
DefaultDirName={autopf}\{#AppNameEn}
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.18362
WizardStyle=modern
WizardSizePercent=110
SetupIconFile=..\resources\ayime.ico
UninstallDisplayIcon={app}\ayime.ico
UninstallDisplayName={#AppName}
LicenseFile={#Stage}\legal\LICENSE.txt
OutputBaseFilename=AYIME-{#AppVersion}-setup
OutputDir=output
Compression=lzma2/ultra64
SolidCompression=yes
; Never close applications: they keep the old text service until they exit.
CloseApplications=no
RestartApplications=no
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppNameEn}
VersionInfoDescription={#AppName} 安装程序

[Languages]
Name: "zh"; MessagesFile: "ChineseSimplified.isl"

[InstallDelete]
; Default font of versions before 0.1.31.
Type: files; Name: "{app}\fonts\HarmonyOS_Sans*"
; Fixed weights of 0.1.32, replaced by the variable fonts.
Type: files; Name: "{app}\fonts\AtlanYueySans*-*.ttf"

[Files]
Source: "{#Stage}\AYIMEServer.exe"; DestDir: "{app}"; Flags: ignoreversion restartreplace uninsrestartdelete
Source: "{#Stage}\*.dll"; Excludes: "AYIME.*.dll"; DestDir: "{app}"; Flags: ignoreversion restartreplace uninsrestartdelete
Source: "{#Stage}\ayime.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Stage}\AYIMESettings.exe"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist restartreplace uninsrestartdelete
Source: "{#Stage}\settings\*"; DestDir: "{app}\settings"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "{#Stage}\data\*"; DestDir: "{app}\data"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Stage}\fonts\*"; DestDir: "{app}\fonts"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "{#Stage}\legal\*"; DestDir: "{app}\legal"; Flags: ignoreversion

; Text service. x86 everywhere (32-bit apps); x64, or on Windows on ARM one ARM64X DLL
; that both native ARM64 apps and emulated x64 apps load.
Source: "{#Stage}\AYIME.x86.dll"; DestDir: "{#TsfDir}"; Flags: ignoreversion regserver 32bit restartreplace uninsrestartdelete
Source: "{#Stage}\AYIME.x64.dll"; DestDir: "{#TsfDir}"; Flags: ignoreversion regserver 64bit restartreplace uninsrestartdelete; Check: IsX64Machine
Source: "{#Stage}\AYIME.arm64x.dll"; DestDir: "{#TsfDir}"; Flags: ignoreversion regserver 64bit restartreplace uninsrestartdelete; Check: IsArm64Machine

[Registry]
Root: HKLM; Subkey: "Software\AY-IME"; ValueType: string; ValueName: "InstallDir"; ValueData: "{app}"; Flags: uninsdeletekey
Root: HKLM; Subkey: "Software\AY-IME"; ValueType: string; ValueName: "Version"; ValueData: "{#AppVersion}"
; Start the engine at sign-in for every user.
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "AYIMEServer"; ValueData: """{app}\AYIMEServer.exe"""; Flags: uninsdeletevalue

[Icons]
Name: "{autoprograms}\月影输入法 设置"; Filename: "{app}\AYIMESettings.exe"; IconFilename: "{app}\ayime.ico"; Check: HasSettingsApp

[Run]
; LAN sync (off until the user turns it on). Windows calls new networks "public" unless told
; otherwise, so the rule is for every kind of network, but only for the addresses of a local one.
; Older rules for the program go first, also a block made by the question Windows asks: a block
; wins over any allow. The same rule as in server/Firewall.cpp.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""AY-IME LAN sync"""; Flags: runhidden; StatusMsg: "正在设置局域网同步…"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all dir=in program=""{app}\AYIMEServer.exe"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""AY-IME LAN sync"" dir=in action=allow program=""{app}\AYIMEServer.exe"" protocol=TCP profile=any remoteip=LocalSubnet,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16,100.64.0.0/10,fe80::/10,fc00::/7 enable=yes"; Flags: runhidden
Filename: "{app}\AYIMEServer.exe"; Flags: nowait runasoriginaluser; StatusMsg: "正在启动月影输入法…"
Filename: "{app}\AYIMESettings.exe"; Description: "打开月影输入法设置"; Flags: nowait postinstall runasoriginaluser skipifsilent skipifdoesntexist
Filename: "ms-settings:regionlanguage"; Description: "打开「语言和区域」以添加输入法"; Flags: shellexec nowait postinstall runasoriginaluser skipifsilent unchecked

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/IM AYIMESettings.exe"; Flags: runhidden waituntilterminated; RunOnceId: "StopSettings"
Filename: "{app}\AYIMEServer.exe"; Parameters: "/quit"; Flags: runhidden waituntilterminated; RunOnceId: "StopServer"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""AY-IME LAN sync"""; Flags: runhidden; RunOnceId: "FirewallRule"

[UninstallDelete]
Type: filesandordirs; Name: "{app}\tsf"

[Messages]
zh.FinishedLabel=月影输入法已安装。%n%n在任务栏右下角的输入法列表中选择「月影输入法」即可使用（Win + 空格 切换）。已打开的程序会自动换用新版本。
zh.FinishedRestartLabel=月影输入法已安装。%n%n现在打开的一些程序还在使用旧版输入法，要让它们也用上新版本，请重新启动电脑（或逐个重新打开这些程序）。只有这一次需要，以后更新会自动换用新版本。%n%n现在重新启动吗？

[Code]
function HasSettingsApp: Boolean;
begin
  Result := FileExists(ExpandConstant('{app}\AYIMESettings.exe'));
end;

function IsX64Machine: Boolean;
begin
  Result := ProcessorArchitecture = paX64;
end;

function IsArm64Machine: Boolean;
begin
  Result := ProcessorArchitecture = paARM64;
end;

procedure StopServer;
var
  Code: Integer;
  Exe: String;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM AYIMESettings.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Exe := ExpandConstant('{app}\AYIMEServer.exe');
  if FileExists(Exe) then
    Exec(Exe, '/quit', '', SW_HIDE, ewWaitUntilTerminated, Code);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopServer;
  Result := '';
end;

{ Remove text-service folders of older versions. A folder still loaded by a
  running application stays until a later update removes it. }
var
  OldServiceInUse: Boolean;

{ Versions up to 0.1.42 stay at work in open programs; later ones hand over. }
function CannotHandOver(Version: String): Boolean;
begin
  Result := (Pos('0.1.', Version) = 1) and (StrToIntDef(Copy(Version, 5, 10), 0) <= 42);
end;

procedure CleanOldTextServices;
var
  Find: TFindRec;
  Root, Current, Path: String;
begin
  Root := ExpandConstant('{app}\tsf');
  Current := '{#AppVersion}';
  if FindFirst(Root + '\*', Find) then
  try
    repeat
      if (Find.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0) and
         (Find.Name <> '.') and (Find.Name <> '..') and (Find.Name <> Current) then
      begin
        Path := Root + '\' + Find.Name;
        if not DelTree(Path, True, True, True) then
        begin
          Log('Old text service still in use: ' + Path);
          if CannotHandOver(Find.Name) then
            OldServiceInUse := True;
        end;
      end;
    until not FindNext(Find);
  finally
    FindClose(Find);
  end;
end;

function NeedRestart: Boolean;
begin
  Result := OldServiceInUse;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    CleanOldTextServices;
end;
