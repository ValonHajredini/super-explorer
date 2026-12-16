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
; takes back what Settings ▸ "Open folders in Super Explorer" wrote (folders, drives, Win+E): only values that are ours
Filename: "{app}\SuperExplorer.exe"; Parameters: "--remove-folder-handler"; Flags: runhidden waituntilterminated; RunOnceId: "SuperExplorerRemoveFolderHandler"

[Code]
// An update: the running app is asked to end before any file is replaced (SuperExplorer.exe --quit saves the session and closes
// the windows itself, then waits until the app is gone). Setup's own "close applications" step stays as the fallback, e.g. for a
// version too old to understand --quit.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Exe: String;
  Code: Integer;
begin
  Exe := ExpandConstant('{app}\SuperExplorer.exe');
  if FileExists(Exe) then
    Exec(Exe, '--quit', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Result := '';
end;

// The same for the uninstaller: the app ends itself first.
function InitializeUninstall(): Boolean;
var
  Exe: String;
  Code: Integer;
begin
  Exe := ExpandConstant('{app}\SuperExplorer.exe');
  if FileExists(Exe) then
    Exec(Exe, '--quit', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Result := True;
end;
