; Inno Setup 6 script for Alkemio Messenger (Windows 10/11 x64, per-user — no UAC admin prompt).
; Compile via:
;   iscc /DMyAppVersion=0.0.1 /DStageDir="C:\...\windows-stage" /DOutputDir="C:\...\dist" alkemio-installer.iss

#ifndef MyAppVersion
  #define MyAppVersion "0.0.1"
#endif

#ifndef StageDir
  #define StageDir "..\..\build\windows-stage"
#endif

#ifndef OutputDir
  #define OutputDir "..\..\build\dist"
#endif

#ifndef LicensePath
  #define LicensePath "..\..\..\..\LICENSE"
#endif

#define MyAppName "Alkemio Messenger"
#define MyAppPublisher "Alkemio"
#define MyAppURL "https://alkem.io"
#define MyAppRepoURL "https://github.com/antst/alkemio-messenger"
#define MyAppExeName "alkemio-desktop.exe"

[Setup]
; Stable AppId (matches CPACK_WIX_UPGRADE_GUID) so future 0.0.X releases upgrade cleanly in place.
AppId={{4D1A5F3E-8E94-4F6B-9B7C-A9F5C2D1E801}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppRepoURL}/issues
AppUpdatesURL={#MyAppRepoURL}/releases
DefaultDirName={localappdata}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; Per-user install by default (no UAC elevation required); supports /ALLUSERS if explicitly requested.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
RestartApplications=yes
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
#if FileExists(LicensePath)
LicenseFile={#LicensePath}
#endif
OutputDir={#OutputDir}
OutputBaseFilename=Alkemio-Messenger-v{#MyAppVersion}-win64-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
