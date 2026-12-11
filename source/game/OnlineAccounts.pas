unit OnlineAccounts;

{$I GameOptions.inc}

interface

// Character registry: a character created through the regular New Game flow is
// saved as its own file under <SR_USER_DIR>\accounts\<name>.sav and becomes the
// server-bound profile. The server world stays separate from these files.

function OnlineAccountsDirectory: string;
function BindCurrentCharacter(const Name: string): Boolean;
function CharacterSavePath(const Name: string): string;

implementation

uses
  SysUtils,
  GameDiagnostics,
  GR_Main,
  aGalaxy,
  aPlayer,
  OnlineSaveGate,
  aSaveLoad;

function OnlineAccountsDirectory: string;
begin
  Result := string(GetGameUserDirectory) + 'accounts';
end;

function CharacterSavePath(const Name: string): string;
var
  Safe: string;
  I: Integer;
begin
  Safe := '';
  for I := 1 to Length(Name) do
    if Name[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      Safe := Safe + Name[I]
    else if Name[I] = ' ' then
      Safe := Safe + '_';
  if Safe = '' then
    Safe := 'character';
  Result := OnlineAccountsDirectory + PathDelim + Safe + '.sav';
end;

function BindCurrentCharacter(const Name: string): Boolean;
var
  Path: WideString;
begin
  Result := False;
  if (Galaxy = nil) or (GetPlayer = nil) then
    Exit;
  ForceDirectories(OnlineAccountsDirectory);
  Path := UTF8Decode(CharacterSavePath(Name));
  try
    OnlineAllowSaveDuringSession := True;
    try
      Result := SaveGameToFile(Path, 'character ' + Name);
    finally
      OnlineAllowSaveDuringSession := False;
    end;
  except
    on E: Exception do
    begin
      OnlineAllowSaveDuringSession := False;
      LogGameMessage(gllWarning, 'online', 'Character bind failed: ' + E.Message);
      Exit;
    end;
  end;
  if Result then
    LogGameMessage(gllInfo, 'online', 'Character bound: ' + CharacterSavePath(Name))
  else
    LogGameMessage(gllWarning, 'online', 'Character bind failed');
end;

end.
