unit OnlineTurnSnapshot;

{$I GameOptions.inc}

interface

uses
  Classes,
  SysUtils;

const
  OnlineSnapshotVersion = 1;
  OnlineSnapshotMaxShips = 8192;
  OnlineSnapshotMaxCoordinate = 1000000;

type
  TOnlineShipState = record
    ShipId: Cardinal;
    X: Single;
    Y: Single;
    Order: Byte;
    DestinationX: Single;
    DestinationY: Single;
  end;

  TOnlineTurnState = record
    Turn: Integer;
    StarId: Cardinal;
    PlayerShipId: Cardinal;
    Ships: array of TOnlineShipState;
  end;

var
  OnlineSnapshotCaptureEnabled: Boolean = False;

// Capture only at a completed turn boundary, while the calculation owns the star.
procedure CaptureOnlineTurn(Turn: Integer; StarId, PlayerShipId: Cardinal; Ships: TList);

// Readers receive a deep copy and never access live game objects or worker memory.
function CopyLatestOnlineTurn(out Snapshot: TOnlineTurnState): Boolean;

// ROS1, little-endian fields, 22-byte header and 21 bytes per ship.
function EncodeOnlineTurn(const Snapshot: TOnlineTurnState): TBytes;
function TryDecodeOnlineTurn(const Data: TBytes; out Snapshot: TOnlineTurnState): Boolean;
function IsValidOnlineTurnState(const Snapshot: TOnlineTurnState): Boolean;

implementation

uses
  Math,
  aShip;

const
  HeaderBytes = 22;
  ShipBytes = 21;

var
  SnapshotLock: TRTLCriticalSection;
  LatestSnapshot: TOnlineTurnState;
  HasSnapshot: Boolean = False;

procedure ClearLatestOnlineTurn;
begin
  EnterCriticalSection(SnapshotLock);
  try
    LatestSnapshot.Turn := 0;
    LatestSnapshot.StarId := 0;
    LatestSnapshot.PlayerShipId := 0;
    SetLength(LatestSnapshot.Ships, 0);
    HasSnapshot := False;
  finally
    LeaveCriticalSection(SnapshotLock);
  end;
end;

procedure CaptureOnlineTurn(Turn: Integer; StarId, PlayerShipId: Cardinal; Ships: TList);
var
  Next: TOnlineTurnState;
  Entry: TOnlineShipState;
  Ship: TShip;
  I, J, Count: Integer;
begin
  if not OnlineSnapshotCaptureEnabled or (Ships = nil) then
    Exit;
  Next.Turn := Turn;
  Next.StarId := StarId;
  Next.PlayerShipId := PlayerShipId;
  SetLength(Next.Ships, Ships.Count);
  Count := 0;
  for I := 0 to Ships.Count - 1 do
    if TObject(Ships[I]) is TShip then
    begin
      if Count >= OnlineSnapshotMaxShips then
      begin
        ClearLatestOnlineTurn;
        Exit;
      end;
      Ship := TShip(Ships[I]);
      Next.Ships[Count].ShipId := Ship.Id;
      Next.Ships[Count].X := Ship.Position.X;
      Next.Ships[Count].Y := Ship.Position.Y;
      Next.Ships[Count].Order := Byte(Ord(Ship.Order));
      Next.Ships[Count].DestinationX := Ship.OrderDestination.X;
      Next.Ships[Count].DestinationY := Ship.OrderDestination.Y;
      Inc(Count);
    end;
  SetLength(Next.Ships, Count);
  // List iteration order is not a network identity. Canonicalize by stable ID.
  for I := 1 to Count - 1 do
  begin
    Entry := Next.Ships[I];
    J := I - 1;
    while (J >= 0) and (Next.Ships[J].ShipId > Entry.ShipId) do
    begin
      Next.Ships[J + 1] := Next.Ships[J];
      Dec(J);
    end;
    Next.Ships[J + 1] := Entry;
  end;
  if not IsValidOnlineTurnState(Next) then
  begin
    ClearLatestOnlineTurn;
    Exit;
  end;
  EnterCriticalSection(SnapshotLock);
  try
    LatestSnapshot := Next;
    HasSnapshot := True;
  finally
    LeaveCriticalSection(SnapshotLock);
  end;
end;

function IsValidOnlineTurnState(const Snapshot: TOnlineTurnState): Boolean;
var
  I: Integer;
  Ship: TOnlineShipState;
begin
  Result := False;
  if (Snapshot.Turn < 0) or (Snapshot.StarId = 0)
      or (Snapshot.PlayerShipId = 0)
      or (Length(Snapshot.Ships) > OnlineSnapshotMaxShips) then
    Exit;
  for I := 0 to High(Snapshot.Ships) do
  begin
    Ship := Snapshot.Ships[I];
    if (Ship.ShipId = 0)
        or ((I > 0) and (Snapshot.Ships[I - 1].ShipId >= Ship.ShipId))
        or (Ship.Order > Ord(High(TShipOrder)))
        or IsNan(Ship.X) or IsNan(Ship.Y)
        or IsNan(Ship.DestinationX) or IsNan(Ship.DestinationY)
        or IsInfinite(Ship.X) or IsInfinite(Ship.Y)
        or IsInfinite(Ship.DestinationX) or IsInfinite(Ship.DestinationY)
        or (Abs(Ship.X) > OnlineSnapshotMaxCoordinate)
        or (Abs(Ship.Y) > OnlineSnapshotMaxCoordinate)
        or (Abs(Ship.DestinationX) > OnlineSnapshotMaxCoordinate)
        or (Abs(Ship.DestinationY) > OnlineSnapshotMaxCoordinate) then
      Exit;
  end;
  Result := True;
end;

function CopyLatestOnlineTurn(out Snapshot: TOnlineTurnState): Boolean;
var
  I: Integer;
begin
  EnterCriticalSection(SnapshotLock);
  try
    Result := HasSnapshot;
    if not Result then
    begin
      Snapshot.Turn := 0;
      Snapshot.StarId := 0;
      Snapshot.PlayerShipId := 0;
      SetLength(Snapshot.Ships, 0);
      Exit;
    end;
    Snapshot.Turn := LatestSnapshot.Turn;
    Snapshot.StarId := LatestSnapshot.StarId;
    Snapshot.PlayerShipId := LatestSnapshot.PlayerShipId;
    SetLength(Snapshot.Ships, Length(LatestSnapshot.Ships));
    for I := 0 to High(Snapshot.Ships) do
      Snapshot.Ships[I] := LatestSnapshot.Ships[I];
  finally
    LeaveCriticalSection(SnapshotLock);
  end;
end;

procedure Put16(var Data: TBytes; var Offset: Integer; Value: Word);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Inc(Offset, 2);
end;

procedure Put32(var Data: TBytes; var Offset: Integer; Value: Cardinal);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
  Inc(Offset, 4);
end;

procedure PutFloat(var Data: TBytes; var Offset: Integer; Value: Single);
var
  Bits: Cardinal;
begin
  Move(Value, Bits, SizeOf(Bits));
  Put32(Data, Offset, Bits);
end;

function Get16(const Data: TBytes; var Offset: Integer): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
  Inc(Offset, 2);
end;

function Get32(const Data: TBytes; var Offset: Integer): Cardinal;
begin
  Result := Cardinal(Data[Offset])
      or (Cardinal(Data[Offset + 1]) shl 8)
      or (Cardinal(Data[Offset + 2]) shl 16)
      or (Cardinal(Data[Offset + 3]) shl 24);
  Inc(Offset, 4);
end;

function GetFloat(const Data: TBytes; var Offset: Integer): Single;
var
  Bits: Cardinal;
begin
  Bits := Get32(Data, Offset);
  Move(Bits, Result, SizeOf(Result));
end;

function EncodeOnlineTurn(const Snapshot: TOnlineTurnState): TBytes;
var
  I, Offset: Integer;
begin
  if not IsValidOnlineTurnState(Snapshot) then
    raise ERangeError.Create('Online snapshot contains invalid state');
  SetLength(Result, HeaderBytes + Length(Snapshot.Ships) * ShipBytes);
  Result[0] := Ord('R');
  Result[1] := Ord('O');
  Result[2] := Ord('S');
  Result[3] := Ord('1');
  Offset := 4;
  Put16(Result, Offset, OnlineSnapshotVersion);
  Put32(Result, Offset, Cardinal(Snapshot.Turn));
  Put32(Result, Offset, Snapshot.StarId);
  Put32(Result, Offset, Snapshot.PlayerShipId);
  Put32(Result, Offset, Cardinal(Length(Snapshot.Ships)));
  for I := 0 to High(Snapshot.Ships) do
  begin
    Put32(Result, Offset, Snapshot.Ships[I].ShipId);
    PutFloat(Result, Offset, Snapshot.Ships[I].X);
    PutFloat(Result, Offset, Snapshot.Ships[I].Y);
    Result[Offset] := Snapshot.Ships[I].Order;
    Inc(Offset);
    PutFloat(Result, Offset, Snapshot.Ships[I].DestinationX);
    PutFloat(Result, Offset, Snapshot.Ships[I].DestinationY);
  end;
end;

function TryDecodeOnlineTurn(const Data: TBytes; out Snapshot: TOnlineTurnState): Boolean;
var
  Count: Cardinal;
  I, Offset: Integer;
begin
  Result := False;
  Snapshot.Turn := 0;
  Snapshot.StarId := 0;
  Snapshot.PlayerShipId := 0;
  SetLength(Snapshot.Ships, 0);
  if (Length(Data) < HeaderBytes)
      or (Data[0] <> Ord('R')) or (Data[1] <> Ord('O'))
      or (Data[2] <> Ord('S')) or (Data[3] <> Ord('1')) then
    Exit;
  Offset := 4;
  if Get16(Data, Offset) <> OnlineSnapshotVersion then
    Exit;
  Snapshot.Turn := Integer(Get32(Data, Offset));
  Snapshot.StarId := Get32(Data, Offset);
  Snapshot.PlayerShipId := Get32(Data, Offset);
  Count := Get32(Data, Offset);
  if (Count > OnlineSnapshotMaxShips)
      or (Length(Data) <> HeaderBytes + Integer(Count) * ShipBytes) then
    Exit;
  SetLength(Snapshot.Ships, Count);
  for I := 0 to Integer(Count) - 1 do
  begin
    Snapshot.Ships[I].ShipId := Get32(Data, Offset);
    Snapshot.Ships[I].X := GetFloat(Data, Offset);
    Snapshot.Ships[I].Y := GetFloat(Data, Offset);
    Snapshot.Ships[I].Order := Data[Offset];
    Inc(Offset);
    Snapshot.Ships[I].DestinationX := GetFloat(Data, Offset);
    Snapshot.Ships[I].DestinationY := GetFloat(Data, Offset);
  end;
  Result := IsValidOnlineTurnState(Snapshot);
  if not Result then
  begin
    Snapshot.Turn := 0;
    Snapshot.StarId := 0;
    Snapshot.PlayerShipId := 0;
    SetLength(Snapshot.Ships, 0);
  end;
end;

initialization
  InitCriticalSection(SnapshotLock);
  OnlineSnapshotCaptureEnabled := GetEnvironmentVariable('RANGERS_ONLINE_CAPTURE') = '1';
finalization
  DoneCriticalSection(SnapshotLock);
end.
