#ifndef Version
  #error Pass Version, Build, Bundle, Output and Suffix as compiler defines.
#endif
#define Project "https://github.com/Thunder-Liu-bit/Jelivo"
[Setup]
AppId={{C3A24A11-44DF-41D3-82D5-355F306F057E}
AppName=Jelivo
AppVersion={#Version}
AppPublisher=Thunder-Liu-bit
AppPublisherURL={#Project}
AppSupportURL={#Project}/issues
AppUpdatesURL={#Project}/releases/latest
VersionInfoVersion={#Version}.{#Build}
VersionInfoProductVersion={#Version}.{#Build}
DefaultDirName={autopf}\Jelivo
DefaultGroupName=Jelivo
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
UninstallDisplayIcon={app}\jelivo.exe
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
OutputDir={#Output}
OutputBaseFilename=Jelivo_windows_{#Version}+{#Build}{#Suffix}_setup
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UsePreviousAppDir=yes
CloseApplications=yes
RestartApplications=no
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#if FileExists(CompilerPath + "Languages\ChineseSimplified.isl")
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#endif
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{group}\Jelivo"; Filename: "{app}\jelivo.exe"; AppUserModelID: "io.github.thunderliubit.jelivo"
Name: "{autodesktop}\Jelivo"; Filename: "{app}\jelivo.exe"; Tasks: desktopicon; AppUserModelID: "io.github.thunderliubit.jelivo"
[Run]
Filename: "{app}\jelivo.exe"; Description: "{cm:LaunchProgram,Jelivo}"; Flags: nowait postinstall skipifsilent
[Code]
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\kelivo.exe')) then
    Result := 'This folder contains Kelivo. Choose a separate folder for Jelivo.';
end;
