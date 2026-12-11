unit OnlineServerWorld;

{$I GameOptions.inc}

interface

// Dedicated server world state: the whole galaxy/map (stars, planets, ships,
// items, stations, relations) is persisted in its own save file, independent
// of any player's personal save. The first start bootstraps from a seed save;
// all later starts load the world file and never touch player saves.

function OnlineServerMode: Boolean;
function OnlineServerWorldPathNative: string;
function OnlineServerBootstrapSave(const SeedSave: string): string;
procedure EnsureOnlineServerWorldSaved;
procedure SaveOnlineServerWorld;

implementation

uses
  SysUtils,
  GameDiagnostics,
  OnlineSaveGate,
  aGalaxy,
  aPlayer,
  GR_Main,
  aSaveLoad;

function EnvText(const Name: string): string;
begin
  Result := Trim(GetEnvironmentVariable(Name));
end;

function OnlineServerMode: Boolean;
begin
  Result := EnvText('RANGERS_ONLINE_SERVER') = '1';
end;

function OnlineServerWorldPathNative: string;
begin
  Result := EnvText('RANGERS_ONLINE_WORLD_SAVE');
  if Result = '' then
    Result := string(GetGameUserDirectory) + 'server-world.sav';
end;

function OnlineServerBootstrapSave(const SeedSave: string): string;
begin
  Result := SeedSave;
  if not OnlineServerMode then
    Exit;
  if FileExists(OnlineServerWorldPathNative) then
    Result := OnlineServerWorldPathNative
  else if Result = '' then
    Result := OnlineServerWorldPathNative;
end;

procedure SaveOnlineServerWorld;
var
  Path: WideString;
begin
  if not OnlineServerMode or (Galaxy = nil) or (GetPlayer = nil) then
    Exit;
  Path := UTF8Decode(OnlineServerWorldPathNative);
  try
    OnlineAllowSaveDuringSession := True;
    try
      if SaveGameToFile(Path, 'server world') then
        LogGameMessage(gllInfo, 'online', 'Server world saved: ' + OnlineServerWorldPathNative)
      else
        LogGameMessage(gllWarning, 'online', 'Server world save failed');
    finally
      OnlineAllowSaveDuringSession := False;
    end;
  except
    on E: Exception do
    begin
      OnlineAllowSaveDuringSession := False;
      LogGameMessage(gllWarning, 'online', 'Server world save failed: ' + E.Message);
    end;
  end;
end;

procedure EnsureOnlineServerWorldSaved;
begin
  if not OnlineServerMode then
    Exit;
  if not FileExists(OnlineServerWorldPathNative) then
    SaveOnlineServerWorld;
end;

end.
