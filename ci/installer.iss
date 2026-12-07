#define AppName "Folio"
#define AppVer GetEnv("APP_VER")

[Setup]
AppId={{7E3F2B1C-5A9D-4C6E-9B8A-A57D10A1B2C3}
AppName={#AppName}
AppVersion={#AppVer}
AppPublisher=Giacomo Corica
DefaultDirName={localappdata}\Programs\Folio
DefaultGroupName={#AppName}
PrivilegesRequired=lowest
OutputDir=..\
OutputBaseFilename=Folio-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes
UninstallDisplayIcon={app}\app_studio.exe

[Languages]
Name: "it"; MessagesFile: "compiler:Languages\Italian.isl"

[Tasks]
Name: "desktopicon"; Description: "Crea un'icona sul desktop"; GroupDescription: "Icone:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\app_studio.exe"
Name: "{userdesktop}\{#AppName}"; Filename: "{app}\app_studio.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Classes\AppStudio.Documento"; ValueType: string; ValueData: "Documento Folio"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AppStudio.Documento\DefaultIcon"; ValueType: string; ValueData: "{app}\app_studio.exe,0"
Root: HKCU; Subkey: "Software\Classes\AppStudio.Documento\shell\open\command"; ValueType: string; ValueData: """{app}\app_studio.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "AppStudio.Documento"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.docx\OpenWithProgids"; ValueType: string; ValueName: "AppStudio.Documento"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.xlsx\OpenWithProgids"; ValueType: string; ValueName: "AppStudio.Documento"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.pptx\OpenWithProgids"; ValueType: string; ValueName: "AppStudio.Documento"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.csv\OpenWithProgids"; ValueType: string; ValueName: "AppStudio.Documento"; ValueData: ""; Flags: uninsdeletevalue

[Run]
Filename: "{app}\app_studio.exe"; Description: "Apri Folio"; Flags: nowait postinstall skipifsilent
