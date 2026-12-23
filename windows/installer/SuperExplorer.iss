; Super Explorer — per-user installer (Inno Setup 6). Built by build-installer.ps1, which passes:
;   /DAppVersion=0.9.1  /DAppBuild=212  /DSourceDir=<publish folder>  /DOutputDir=<folder>
; No admin: everything goes under %LOCALAPPDATA%\Programs and HKCU. Nothing here runs at build time on its own.
#ifndef AppVersion
  #error Pass /DAppVersion=<VERSION file>
#endif
#ifndef AppBuild
  #define AppBuild "0"
#endif
#ifndef SourceDir
  #error Pass /DSourceDir=<the published app folder>
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

[Setup]
AppId={{B2E4C7D0-5A3F-4E71-9C0B-6D1E2F8A9C35}
AppName=Super Explorer
AppVersion={#AppVersion}
AppVerName=Super Explorer {#AppVersion} ({#AppBuild})
AppPublisher=Super Explorer
AppPublisherURL=https://github.com/ValonHajredini/super-explorer
AppSupportURL=https://github.com/ValonHajredini/super-explorer/issues
VersionInfoVersion={#AppVersion}.{#AppBuild}
VersionInfoProductVersion={#AppVersion}.{#AppBuild}
VersionInfoDescription=Super Explorer setup
; per user, no admin, no UAC prompt
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=
DefaultDirName={localappdata}\Programs\Super Explorer
DefaultGroupName=Super Explorer
DisableProgramGroupPage=yes
DisableDirPage=auto
UsePreviousAppDir=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=SuperExplorer-{#AppVersion}-setup
SetupIconFile={#SourceDir}\Assets\SuperExplorer.ico
UninstallDisplayIcon={app}\SuperExplorer.exe
UninstallDisplayName=Super Explorer
LicenseFile={#SourceDir}\LICENSE.txt
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
DisableWelcomePage=no
; the pictures Codex drew (no words in them), cut by wizard\make-wizard-images.ps1 for 100 / 125 / 150 / 200 % display scaling
WizardImageFile=wizard\side-164x314.bmp,wizard\side-205x392.bmp,wizard\side-246x471.bmp,wizard\side-328x628.bmp
WizardSmallImageFile=wizard\tile-55x55.bmp,wizard\tile-69x69.bmp,wizard\tile-82x82.bmp,wizard\tile-110x110.bmp
; the running app holds its files: ask to close it, never kill it
CloseApplications=yes
RestartApplications=no

[Tasks]
; an extra right-click verb for folders — NOT the default verb (Settings ▸ "Open folders in Super Explorer" does that)
Name: "contextmenu"; Description: "Add ""Open in Super Explorer"" to the right-click menu of folders"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\Super Explorer"; Filename: "{app}\SuperExplorer.exe"

[Registry]
; same key and command line as the app's own entry (FolderHandlerRules), so the switch in Settings and the uninstaller treat it as ours
Root: HKCU; Subkey: "Software\Classes\Directory\shell\SuperExplorer"; ValueType: string; ValueName: ""; ValueData: "Open in Super Explorer"; Tasks: contextmenu; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Directory\shell\SuperExplorer"; ValueType: string; ValueName: "Icon"; ValueData: """{app}\SuperExplorer.exe"""; Tasks: contextmenu
Root: HKCU; Subkey: "Software\Classes\Directory\shell\SuperExplorer\command"; ValueType: string; ValueName: ""; ValueData: """{app}\SuperExplorer.exe"" --folder-handler ""%1"""; Tasks: contextmenu; Flags: uninsdeletekey

[Run]
Filename: "{app}\SuperExplorer.exe"; Description: "Start Super Explorer"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; takes back what Settings ▸ "Open folders in Super Explorer" wrote (folders, drives, Win+E): only values that are ours.
; It also removes the Super Drop helper's own Run value, writes its switch off and asks a running helper to leave (w_56).
Filename: "{app}\SuperExplorer.exe"; Parameters: "--remove-folder-handler"; Flags: runhidden waituntilterminated; RunOnceId: "SuperExplorerRemoveFolderHandler"

[Code]
// An update or uninstall: the running app is asked to end before any file is replaced or removed (SuperExplorer.exe --quit saves the
// session and closes the windows itself). Only a build that has the bounded --quit is asked: older installed builds (up to 448) do not
// understand it — one even hangs — so for those Setup's own "close applications" step does the closing. Whatever happens, Setup never
// waits for the app for ever: the call is not waited for, and we poll for at most 40 seconds.
const
  QuitMinBuild = 449;

function SupportsQuit(const Exe: String): Boolean;
var
  Ms, Ls: Cardinal;
begin
  Result := GetVersionNumbers(Exe, Ms, Ls) and ((Ls and $FFFF) >= QuitMinBuild);
end;

procedure AskAppToQuit;
var
  Exe: String;
  Code, Waited: Integer;
begin
  Exe := ExpandConstant('{app}\SuperExplorer.exe');
  if not FileExists(Exe) or not SupportsQuit(Exe) then Exit;
  if not Exec(Exe, '--quit', '', SW_HIDE, ewNoWait, Code) then Exit;
  Waited := 0;
  // the app's files are free once it is gone: a running program's file cannot be renamed
  while (Waited < 40000) do
  begin
    if RenameFile(Exe, Exe + '.chk') then
    begin
      RenameFile(Exe + '.chk', Exe);
      Exit;
    end;
    Sleep(250);
    Waited := Waited + 250;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  AskAppToQuit;
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  AskAppToQuit;
  Result := True;
end;
