; Reel's Windows installer (Inno Setup 6). The workflow builds it from pkg\ (the same files as the zip):
;   iscc /DAppVersion=<VERSION> packaging\reel.iss
; For you alone: no administrator password, installed to %LOCALAPPDATA%\Programs\Reel, settings under HKCU.
; It adds Reel to the Start menu and to "Open with" for videos and music (without taking over what opens them),
; makes .reel playlists open in Reel with their own icon, and comes with an uninstaller. Updates run this same
; installer quietly (/VERYSILENT), which replaces the old copy in place.

#ifndef AppVersion
  #define AppVersion "0"
#endif

[Setup]
AppId={{6C1F7E52-9B0A-4E43-A1D2-5E7C0B3F8A41}
AppName=Reel
AppVersion={#AppVersion}
AppVerName=Reel {#AppVersion}
AppPublisher=Reel
AppPublisherURL=https://github.com/kaioker/reel
DefaultDirName={autopf}\Reel
DefaultGroupName=Reel
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
ChangesAssociations=yes
CloseApplications=force
RestartApplications=no
SetupIconFile=reel.ico
UninstallDisplayIcon={app}\reel.ico
UninstallDisplayName=Reel
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir=..\out
OutputBaseFilename=Reel-Setup-windows-x86_64

[Tasks]
Name: "desktopicon"; Description: "Put Reel on the desktop"; Flags: unchecked

[InstallDelete]
; an update brings a whole new mpv: leave none of the old one's files behind
Type: filesandordirs; Name: "{app}\mpv"

[Files]
Source: "..\pkg\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
Source: "reel.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "reel-playlist.ico"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Reel"; Filename: "{app}\Reel.exe"; IconFilename: "{app}\reel.ico"; Comment: "A small video player that stays on top"
Name: "{autodesktop}\Reel"; Filename: "{app}\Reel.exe"; IconFilename: "{app}\reel.ico"; Tasks: desktopicon

[Registry]
; Reel as an app Windows knows: its name and icon in "Open with", and the kinds of file it plays
Root: HKA; Subkey: "Software\Classes\Applications\Reel.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Reel"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Applications\Reel.exe\DefaultIcon"; ValueType: string; ValueData: "{app}\reel.ico"
Root: HKA; Subkey: "Software\Classes\Applications\Reel.exe\shell\open\command"; ValueType: string; ValueData: """{app}\Reel.exe"" ""%1"""
; what "Open with → Reel" runs for a video or song
Root: HKA; Subkey: "Software\Classes\Reel.Media"; ValueType: string; ValueData: "Media file"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Reel.Media\DefaultIcon"; ValueType: string; ValueData: "{app}\reel.ico"
Root: HKA; Subkey: "Software\Classes\Reel.Media\shell\open"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Reel"
Root: HKA; Subkey: "Software\Classes\Reel.Media\shell\open\command"; ValueType: string; ValueData: """{app}\Reel.exe"" ""%1"""
; .reel playlists open in Reel, with the playlist icon
Root: HKA; Subkey: "Software\Classes\.reel"; ValueType: string; ValueData: "Reel.Playlist"; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.reel\OpenWithProgids"; ValueType: string; ValueName: "Reel.Playlist"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\Reel.Playlist"; ValueType: string; ValueData: "Reel playlist"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Reel.Playlist\DefaultIcon"; ValueType: string; ValueData: "{app}\reel-playlist.ico"
Root: HKA; Subkey: "Software\Classes\Reel.Playlist\shell\open\command"; ValueType: string; ValueData: """{app}\Reel.exe"" ""%1"""
Root: HKA; Subkey: "Software\Classes\Applications\Reel.exe\SupportedTypes"; ValueType: string; ValueName: ".reel"; ValueData: ""
; (an empty text value: with ValueType none, Inno Setup makes the key but never writes the value)
#define Media(Ext) \
  "Root: HKA; Subkey: ""Software\Classes\" + Ext + "\OpenWithProgids""; ValueType: string; ValueName: ""Reel.Media""; ValueData: """"; Flags: uninsdeletevalue" + NewLine + \
  "Root: HKA; Subkey: ""Software\Classes\Applications\Reel.exe\SupportedTypes""; ValueType: string; ValueName: """ + Ext + """; ValueData: """"" + NewLine
#emit Media(".mp4")
#emit Media(".m4v")
#emit Media(".mkv")
#emit Media(".webm")
#emit Media(".mov")
#emit Media(".avi")
#emit Media(".wmv")
#emit Media(".flv")
#emit Media(".mpg")
#emit Media(".mpeg")
#emit Media(".ts")
#emit Media(".3gp")
#emit Media(".ogv")
#emit Media(".mp3")
#emit Media(".m4a")
#emit Media(".aac")
#emit Media(".flac")
#emit Media(".ogg")
#emit Media(".opus")
#emit Media(".wav")

[Run]
Filename: "{app}\Reel.exe"; Description: "Open Reel"; Flags: nowait postinstall skipifsilent
; an update Reel ran quietly (/relaunch=1): open Reel again where you were
Filename: "{app}\Reel.exe"; Flags: nowait; Check: Relaunch

[Code]
function Relaunch: Boolean;
begin
  Result := ExpandConstant('{param:relaunch|0}') = '1';
end;
