unit OnlineTurnAuthority;

{$I GameOptions.inc}

interface

uses
  aGalaxy,
  aShip,
  OnlineMoveCommand;

const
  OnlineAuthorityMaxPeers = 16;
  OnlineAuthorityMaxCommandsPerTurn = 4096;

type
  TOnlineCommittedMoves = array of TOnlineMove;

  TOnlineQueuedMove = record
    PeerId: Cardinal;
    Command: TOnlineMove;
  end;

  TOnlinePeerState = record
    PeerId: Cardinal;
    ShipId: Cardinal;
    LastSequence: Cardinal;
    Ready: Boolean;
  end;

  TOnlineTurnAuthority = class
  private
    FLock: TRTLCriticalSection;
    FPeers: array of TOnlinePeerState;
    FCommands: array of TOnlineQueuedMove;
    FCurrentTurn: Integer;
    FStarId: Cardinal;
    FStarted: Boolean;
    FCommitted: Boolean;
    function FindPeer(PeerId: Cardinal): Integer;
    function AllPeersReady: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function RegisterPeer(PeerId, ShipId: Cardinal): Boolean;
    function BeginTurn(Turn: Integer; StarId: Cardinal): Boolean;
    function SubmitMove(PeerId: Cardinal; const Command: TOnlineMove): Boolean;
    function MarkReady(PeerId: Cardinal; Turn: Integer): Boolean;
    function IsPeerReady(PeerId: Cardinal): Boolean;
    // At most one batch is produced per turn. Its order is independent of arrival time.
    function TryCommit(out Moves: TOnlineCommittedMoves): Boolean;
    function CompleteTurn(NewTurn: Integer): Boolean;
  end;

// Invoke only from the authoritative simulation thread.
function ApplyOnlineMoveBatch(Star: TStar; CurrentTurn: Integer;
    const Moves: array of TOnlineMove): Integer;

implementation

constructor TOnlineTurnAuthority.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FCurrentTurn := -1;
end;

destructor TOnlineTurnAuthority.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TOnlineTurnAuthority.FindPeer(PeerId: Cardinal): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FPeers) do
    if FPeers[I].PeerId = PeerId then
      Exit(I);
  Result := -1;
end;

function TOnlineTurnAuthority.AllPeersReady: Boolean;
var
  I: Integer;
begin
  Result := Length(FPeers) > 0;
  for I := 0 to High(FPeers) do
    if not FPeers[I].Ready then
      Exit(False);
end;

function TOnlineTurnAuthority.RegisterPeer(PeerId, ShipId: Cardinal): Boolean;
var
  I, Count: Integer;
begin
  Result := False;
  if (PeerId = 0) or (ShipId = 0) then
    Exit;
  EnterCriticalSection(FLock);
  try
    if FStarted or (Length(FPeers) >= OnlineAuthorityMaxPeers)
        or (FindPeer(PeerId) >= 0) then
      Exit;
    for I := 0 to High(FPeers) do
      if FPeers[I].ShipId = ShipId then
        Exit;
    Count := Length(FPeers);
    SetLength(FPeers, Count + 1);
    FPeers[Count].PeerId := PeerId;
    FPeers[Count].ShipId := ShipId;
    FPeers[Count].LastSequence := 0;
    FPeers[Count].Ready := False;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.BeginTurn(Turn: Integer; StarId: Cardinal): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Turn < 0) or (StarId = 0) then
    Exit;
  EnterCriticalSection(FLock);
  try
    if FStarted or (Length(FPeers) = 0)
        or ((FCurrentTurn >= 0) and (Turn <> FCurrentTurn)) then
      Exit;
    FCurrentTurn := Turn;
    FStarId := StarId;
    FCommitted := False;
    SetLength(FCommands, 0);
    for I := 0 to High(FPeers) do
      FPeers[I].Ready := False;
    FStarted := True;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.SubmitMove(PeerId: Cardinal; const Command: TOnlineMove): Boolean;
var
  PeerIndex, Count: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if not FStarted or FCommitted then
      Exit;
    PeerIndex := FindPeer(PeerId);
    if PeerIndex < 0 then
      Exit;
    if FPeers[PeerIndex].Ready then
      Exit;
    if not ValidateOnlineMove(Command, FCurrentTurn, FStarId,
        FPeers[PeerIndex].ShipId, FPeers[PeerIndex].LastSequence) then
      Exit;
    if Length(FCommands) >= OnlineAuthorityMaxCommandsPerTurn then
      Exit;
    Count := Length(FCommands);
    SetLength(FCommands, Count + 1);
    FCommands[Count].PeerId := PeerId;
    FCommands[Count].Command := Command;
    FPeers[PeerIndex].LastSequence := Command.Sequence;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.MarkReady(PeerId: Cardinal; Turn: Integer): Boolean;
var
  PeerIndex: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if not FStarted or FCommitted or (Turn <> FCurrentTurn) then
      Exit;
    PeerIndex := FindPeer(PeerId);
    if (PeerIndex < 0) or FPeers[PeerIndex].Ready then
      Exit;
    FPeers[PeerIndex].Ready := True;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.IsPeerReady(PeerId: Cardinal): Boolean;
var
  PeerIndex: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    PeerIndex := FindPeer(PeerId);
    Result := (PeerIndex >= 0) and FPeers[PeerIndex].Ready;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.TryCommit(out Moves: TOnlineCommittedMoves): Boolean;
var
  I, J: Integer;
  Entry: TOnlineQueuedMove;
begin
  Result := False;
  SetLength(Moves, 0);
  EnterCriticalSection(FLock);
  try
    if not FStarted or FCommitted or not AllPeersReady then
      Exit;
    for I := 1 to High(FCommands) do
    begin
      Entry := FCommands[I];
      J := I - 1;
      while (J >= 0)
          and ((FCommands[J].Command.ShipId > Entry.Command.ShipId)
              or ((FCommands[J].Command.ShipId = Entry.Command.ShipId)
                  and (FCommands[J].Command.Sequence > Entry.Command.Sequence))
              or ((FCommands[J].Command.ShipId = Entry.Command.ShipId)
                  and (FCommands[J].Command.Sequence = Entry.Command.Sequence)
                  and (FCommands[J].PeerId > Entry.PeerId))) do
      begin
        FCommands[J + 1] := FCommands[J];
        Dec(J);
      end;
      FCommands[J + 1] := Entry;
    end;
    SetLength(Moves, Length(FCommands));
    for I := 0 to High(FCommands) do
      Moves[I] := FCommands[I].Command;
    FCommitted := True;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineTurnAuthority.CompleteTurn(NewTurn: Integer): Boolean;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if not FStarted or not FCommitted or (NewTurn <> FCurrentTurn + 1) then
      Exit;
    FCurrentTurn := NewTurn;
    FStarted := False;
    FCommitted := False;
    SetLength(FCommands, 0);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function ApplyOnlineMoveBatch(Star: TStar; CurrentTurn: Integer;
    const Moves: array of TOnlineMove): Integer;
var
  I, J: Integer;
  Ship: TShip;
  LastShipId, LastSequence: Cardinal;
begin
  Result := 0;
  if Star = nil then
    Exit;
  LastShipId := 0;
  LastSequence := 0;
  for I := 0 to High(Moves) do
  begin
    if (I = 0) or (Moves[I].ShipId <> LastShipId) then
    begin
      LastShipId := Moves[I].ShipId;
      LastSequence := 0;
    end;
    Ship := nil;
    for J := 0 to Star.Ships.Count - 1 do
      if TObject(Star.Ships[J]) is TShip then
        if TShip(Star.Ships[J]).Id = Moves[I].ShipId then
        begin
          Ship := TShip(Star.Ships[J]);
          Break;
        end;
    if TryApplyOnlineMove(Moves[I], Ship, CurrentTurn, LastSequence) then
      Inc(Result);
  end;
end;

end.
