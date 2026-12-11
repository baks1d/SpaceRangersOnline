unit OnlineMoveCommand;

{$I GameOptions.inc}

interface

uses
  SysUtils,
  aShip;

const
  OnlineMoveCommandVersion = 1;

type
  TOnlineMoveKind = (omMove = 1, omStop = 2);

  TOnlineMove = record
    Kind: TOnlineMoveKind;
    Turn: Integer;
    StarId: Cardinal;
    ShipId: Cardinal;
    Sequence: Cardinal;
    X: Single;
    Y: Single;
  end;

// ROC1 is a fixed 32-byte, little-endian command. Only movement and stop
// are represented; target-based orders need their own validated commands.
function EncodeOnlineMove(const Command: TOnlineMove): TBytes;
function TryDecodeOnlineMove(const Data: TBytes; out Command: TOnlineMove): Boolean;

// The host supplies the current turn, owned ship and star. The caller must
// persist LastSequence for the player session and advance it after applying.
function ValidateOnlineMove(const Command: TOnlineMove;
    CurrentTurn: Integer; CurrentStarId, OwnedShipId, LastSequence: Cardinal): Boolean;

// Call only on the authoritative simulation thread, with the authenticated
// player's ship. The original game methods enforce movement restrictions.
function TryApplyOnlineMove(const Command: TOnlineMove; OwnedShip: TShip;
    CurrentTurn: Integer; var LastSequence: Cardinal): Boolean;

// Published at the pre-turn boundary. Readers get a copy, never a game object.
procedure PublishOnlineMove(const Command: TOnlineMove);
function CopyLatestOnlineMove(out Command: TOnlineMove): Boolean;

implementation

uses
  Math,
  EC_Struct,
  aGalaxyStruct;

const
  PacketBytes = 32;

var
  CommandLock: TRTLCriticalSection;
  LatestCommand: TOnlineMove;
  HasCommand: Boolean = False;

procedure Put32(var Data: TBytes; var Offset: Integer; Value: Cardinal);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
  Inc(Offset, 4);
end;

function Get32(const Data: TBytes; var Offset: Integer): Cardinal;
begin
  Result := Cardinal(Data[Offset])
      or (Cardinal(Data[Offset + 1]) shl 8)
      or (Cardinal(Data[Offset + 2]) shl 16)
      or (Cardinal(Data[Offset + 3]) shl 24);
  Inc(Offset, 4);
end;

procedure PutFloat(var Data: TBytes; var Offset: Integer; Value: Single);
var
  Bits: Cardinal;
begin
  Move(Value, Bits, SizeOf(Bits));
  Put32(Data, Offset, Bits);
end;

function GetFloat(const Data: TBytes; var Offset: Integer): Single;
var
  Bits: Cardinal;
begin
  Bits := Get32(Data, Offset);
  Move(Bits, Result, SizeOf(Result));
end;

function EncodeOnlineMove(const Command: TOnlineMove): TBytes;
var
  Offset: Integer;
begin
  if not (Command.Kind in [omMove, omStop]) then
    raise ERangeError.Create('Unsupported online move kind');
  SetLength(Result, PacketBytes);
  Result[0] := Ord('R');
  Result[1] := Ord('O');
  Result[2] := Ord('C');
  Result[3] := Ord('1');
  Result[4] := Byte(OnlineMoveCommandVersion);
  Result[5] := 0;
  Result[6] := Byte(Ord(Command.Kind));
  Result[7] := 0;
  Offset := 8;
  Put32(Result, Offset, Cardinal(Command.Turn));
  Put32(Result, Offset, Command.StarId);
  Put32(Result, Offset, Command.ShipId);
  Put32(Result, Offset, Command.Sequence);
  PutFloat(Result, Offset, Command.X);
  PutFloat(Result, Offset, Command.Y);
end;

function TryDecodeOnlineMove(const Data: TBytes; out Command: TOnlineMove): Boolean;
var
  Offset: Integer;
begin
  Result := False;
  FillChar(Command, SizeOf(Command), 0);
  if (Length(Data) <> PacketBytes)
      or (Data[0] <> Ord('R')) or (Data[1] <> Ord('O'))
      or (Data[2] <> Ord('C')) or (Data[3] <> Ord('1'))
      or (Data[4] <> OnlineMoveCommandVersion)
      or (Data[5] <> 0) or (Data[7] <> 0)
      or not (Data[6] in [Ord(omMove), Ord(omStop)]) then
    Exit;
  Command.Kind := TOnlineMoveKind(Data[6]);
  Offset := 8;
  Command.Turn := Integer(Get32(Data, Offset));
  Command.StarId := Get32(Data, Offset);
  Command.ShipId := Get32(Data, Offset);
  Command.Sequence := Get32(Data, Offset);
  Command.X := GetFloat(Data, Offset);
  Command.Y := GetFloat(Data, Offset);
  Result := True;
end;

function ValidateOnlineMove(const Command: TOnlineMove;
    CurrentTurn: Integer; CurrentStarId, OwnedShipId, LastSequence: Cardinal): Boolean;
begin
  Result := (Command.Kind in [omMove, omStop])
      and (Command.Turn = CurrentTurn)
      and (Command.StarId = CurrentStarId)
      and (Command.ShipId = OwnedShipId)
      and (Command.Sequence > LastSequence)
      and not IsNan(Command.X) and not IsNan(Command.Y)
      and not IsInfinite(Command.X) and not IsInfinite(Command.Y)
      and (Abs(Command.X) <= 1000000) and (Abs(Command.Y) <= 1000000);
end;

function TryApplyOnlineMove(const Command: TOnlineMove; OwnedShip: TShip;
    CurrentTurn: Integer; var LastSequence: Cardinal): Boolean;
var
  Destination: TPointF;
begin
  Result := False;
  if (OwnedShip = nil) or (OwnedShip.CurrentStar = nil) then
    Exit;
  if not ValidateOnlineMove(Command, CurrentTurn, OwnedShip.CurrentStar.Id,
      OwnedShip.Id, LastSequence) then
    Exit;
  if Command.Kind = omMove then
  begin
    Destination.X := Command.X;
    Destination.Y := Command.Y;
    OwnedShip.OrderMove(Destination, False);
    if OwnedShip.Order <> soMove then
      Exit;
    OwnedShip.BuildOrderMovementPath(FullPathNodeLimit);
  end
  else
  begin
    OwnedShip.OrderNone(False);
    if OwnedShip.Order <> soNone then
      Exit;
  end;
  LastSequence := Command.Sequence;
  Result := True;
end;

procedure PublishOnlineMove(const Command: TOnlineMove);
begin
  EnterCriticalSection(CommandLock);
  try
    LatestCommand := Command;
    HasCommand := True;
  finally
    LeaveCriticalSection(CommandLock);
  end;
end;

function CopyLatestOnlineMove(out Command: TOnlineMove): Boolean;
begin
  EnterCriticalSection(CommandLock);
  try
    Result := HasCommand;
    if Result then
      Command := LatestCommand
    else
      FillChar(Command, SizeOf(Command), 0);
  finally
    LeaveCriticalSection(CommandLock);
  end;
end;

initialization
  InitCriticalSection(CommandLock);
finalization
  DoneCriticalSection(CommandLock);

end.
