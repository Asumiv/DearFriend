#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif
#ifndef OutputName
  #define OutputName "DearFriend-" + MyAppVersion + "-windows-x64-setup"
#endif

[Setup]
AppId={{7E8C3A42-9F1B-4D6A-A8E5-2C3D4E5F6A7B}
AppName=DearFriend
AppVersion={#MyAppVersion}
AppPublisher=DearFriend
DefaultDirName={autopf}\DearFriend
DefaultGroupName=DearFriend
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\build\installer
OutputBaseFilename={#OutputName}
SetupIconFile=..\runner\resources\app_icon.ico
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
UninstallDisplayIcon={app}\DearFriend.exe

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\DearFriend.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\DearFriend"; Filename: "{app}\DearFriend.exe"
Name: "{autodesktop}\DearFriend"; Filename: "{app}\DearFriend.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\DearFriend.exe"; Description: "{cm:LaunchProgram,DearFriend}"; Flags: nowait postinstall skipifsilent
