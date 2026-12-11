unit OnlineSession;

{$I GameOptions.inc}

interface

uses
  OnlineMoveCommand;

var
  OnlineSessionActive: Boolean = False;
  OnlineSessionHost: Boolean = False;
  OnlineTurnInProgress: Boolean = False;
  OnlineSessionShipId: Cardinal = 0;

function ShouldSuppressLocalTurnSimulation: Boolean;
function TryStartOnlineSession(out ErrorText: WideString): Boolean;
procedure StopOnlineSession;
function BeginOnlineHostTurn(out ErrorText: WideString): Boolean;
function SubmitOnlineClientTurn(out ErrorText: WideString): Boolean;
function ApplyCommittedOnlineMoves: Integer;
function CommittedOnlineMoveCount: Integer;
procedure CompleteOnlineHostTurn(out ErrorText: WideString);
function OnlineSessionStatusText: WideString;
// Client turns are submitted asynchronously; poll from the UI loop.
// Returns 0 while waiting, 1 on applied snapshot, -1 on error.
function PollOnlineClientTurn(out ErrorText: WideString): Integer;

implementation

uses
  Classes,
  SysUtils,
  SyncObjs,
  GameDiagnostics,
  GR_Main,
  ssockets,
  aGalaxy,
  aGalaxyStruct,
  aPlayer,
  aShip,
  OnlineTurnAuthority,
  OnlineTurnSnapshot;

const
  OnlineDefaultPort = 27861;
  OnlineMaxFrameBytes = 200000;
  OnlineHostPeerId = 1;
  OnlineGuestPeerId = 2;

type
  TOnlineSession = class;
  TOnlineClientTurnThread = class;

  TOnlineListener = class(TThread)
  private
    FSession: TOnlineSession;
    FServer: TInetServer;
    FStopped: Boolean;
    procedure HandleConnection(Sender: TObject; Data: TSocketStream);
  protected
    procedure Execute; override;
  public
    constructor Create(Session: TOnlineSession; const BindHost: string; Port: Word);
    destructor Destroy; override;
    procedure Stop;
  end;

  TOnlineSession = class
  private
    FAuthority: TOnlineTurnAuthority;
    FListener: TOnlineListener;
    FReadyEvent: TEvent;
    FCompleteEvent: TEvent;
    FReplySentEvent: TEvent;
    FListeningEvent: TEvent;
    FLock: TRTLCriticalSection;
    FPort: Word;
    FHostName: string;
    FStarId: Cardinal;
    FHostShipId: Cardinal;
    FGuestShipId: Cardinal;
    FHostSequence: Cardinal;
    FGuestSequence: Cardinal;
    FTurn: Integer;
    FSeed: Cardinal;
    FJoined: Boolean;
    FCommittedMoves: TOnlineCommittedMoves;
    FCompletedSnapshot: TBytes;
    FErrorText: string;
    FClientThread: TOnlineClientTurnThread;
    FClientDone: Boolean;
    FClientError: string;
    FClientSnapshot: TBytes;
    procedure SetError(const Text: string);
    function CurrentError: WideString;
    function FindGuestShip: Cardinal;
    function BuildMove(ShipId: Cardinal; var Sequence: Cardinal;
        out Command: TOnlineMove): Boolean;
    procedure SignalCommitIfReady;
    procedure HandleConnection(Data: TSocketStream);
    procedure HandleJoin(Data: TSocketStream; const Request: TBytes);
    procedure HandleTurn(Data: TSocketStream; const Request: TBytes);
    procedure HandleWorldRequest(Data: TSocketStream);
    function MakeJoinRequest: TBytes;
    function AcceptJoin(const Request: TBytes; out Response: TBytes): Boolean;
    function MakeTurnRequest(const Command: TOnlineMove): TBytes;
    function ApplySnapshot(const Data: TBytes): Boolean;
    procedure SetClientTurnResult(const Data: TBytes; const Error: string);
  public
    constructor Create;
    destructor Destroy; override;
    function Start(out ErrorText: WideString): Boolean;
    function BeginHostTurn(out ErrorText: WideString): Boolean;
    function SubmitClientTurn(out ErrorText: WideString): Boolean;
    function PollClientTurn(out ErrorText: WideString): Integer;
    function ApplyMoves: Integer;
    function MoveCount: Integer;
    function StatusText: WideString;
    procedure CompleteHostTurn(out ErrorText: WideString);
    procedure Stop;
  end;

  TOnlineClientTurnThread = class(TThread)
  private
    FSession: TOnlineSession;
    FHost: string;
    FPort: Word;
    FCommand: TOnlineMove;
  protected
    procedure Execute; override;
  public
    constructor Create(Session: TOnlineSession; const Host: string; Port: Word;
        const Command: TOnlineMove);
  end;

var
  Session: TOnlineSession = nil;

procedure Put32(var Data: TBytes; Offset: Integer; Value: Cardinal);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
end;

function Get32(const Data: TBytes; Offset: Integer): Cardinal;
begin
  Result := Cardinal(Data[Offset])
      or (Cardinal(Data[Offset + 1]) shl 8)
      or (Cardinal(Data[Offset + 2]) shl 16)
      or (Cardinal(Data[Offset + 3]) shl 24);
end;

function HasMagic(const Data: TBytes; const Magic: AnsiString): Boolean;
var
  I: Integer;
begin
  Result := Length(Data) >= Length(Magic);
  if not Result then
    Exit;
  for I := 1 to Length(Magic) do
    if Data[I - 1] <> Ord(Magic[I]) then
      Exit(False);
end;

procedure ReadExact(Stream: TStream; var Data; Count: Integer);
var
  Offset, ReadCount: Integer;
begin
  if (Stream = nil) or (Count < 0) then
    raise EReadError.Create('Invalid online stream read');
  Offset := 0;
  while Offset < Count do
  begin
    ReadCount := Stream.Read((PByte(@Data) + Offset)^, Count - Offset);
    if ReadCount <= 0 then
      raise EReadError.Create('Online peer disconnected');
    Inc(Offset, ReadCount);
  end;
end;

procedure WriteFrame(Stream: TStream; const Data: TBytes);
var
  Header: array[0..3] of Byte;
  Size: Cardinal;
begin
  if (Length(Data) = 0) or (Length(Data) > OnlineMaxFrameBytes) then
    raise EWriteError.Create('Invalid online frame size');
  Size := Length(Data);
  Header[0] := Byte(Size);
  Header[1] := Byte(Size shr 8);
  Header[2] := Byte(Size shr 16);
  Header[3] := Byte(Size shr 24);
  Stream.WriteBuffer(Header, SizeOf(Header));
  Stream.WriteBuffer(Data[0], Length(Data));
end;

function ReadFrame(Stream: TStream): TBytes;
var
  Header: array[0..3] of Byte;
  Size: Cardinal;
begin
  ReadExact(Stream, Header, SizeOf(Header));
  Size := Cardinal(Header[0]) or (Cardinal(Header[1]) shl 8)
      or (Cardinal(Header[2]) shl 16) or (Cardinal(Header[3]) shl 24);
  if (Size = 0) or (Size > OnlineMaxFrameBytes) then
    raise EReadError.Create('Invalid online frame size');
  SetLength(Result, Size);
  ReadExact(Stream, Result[0], Size);
end;

function MakeErrorFrame(Code: Cardinal): TBytes;
begin
  SetLength(Result, 8);
  Result[0] := Ord('R');
  Result[1] := Ord('O');
  Result[2] := Ord('E');
  Result[3] := Ord('1');
  Put32(Result, 4, Code);
end;

constructor TOnlineListener.Create(Session: TOnlineSession; const BindHost: string; Port: Word);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FSession := Session;
  FStopped := False;
  FServer := TInetServer.Create(BindHost, Port, nil);
  FServer.OnConnect := HandleConnection;
  // Bind synchronously so a port conflict is reported during session startup.
  FServer.Listen;
end;

destructor TOnlineListener.Destroy;
begin
  Stop;
  FreeAndNil(FServer);
  inherited Destroy;
end;

procedure TOnlineListener.Execute;
begin
  FSession.FListeningEvent.SetEvent;
  try
    FServer.StartAccepting;
  except
    on E: Exception do
      if not Terminated then
        FSession.SetError('TCP server stopped: ' + E.Message);
  end;
end;

procedure TOnlineListener.HandleConnection(Sender: TObject; Data: TSocketStream);
begin
  FSession.HandleConnection(Data);
end;

procedure TOnlineListener.Stop;
begin
  if FStopped then
    Exit;
  FStopped := True;
  Terminate;
  if FServer <> nil then
    try
      FServer.StopAccepting(True);
    except
    end;
end;

constructor TOnlineSession.Create;
begin
  inherited Create;
  FAuthority := nil;
  FListener := nil;
  FReadyEvent := nil;
  FCompleteEvent := nil;
  FReplySentEvent := nil;
  FListeningEvent := nil;
  FClientThread := nil;
  FClientDone := False;
  FClientError := '';
  SetLength(FClientSnapshot, 0);
  InitCriticalSection(FLock);
  FAuthority := TOnlineTurnAuthority.Create;
  FReadyEvent := TEvent.Create(nil, True, False, '');
  FCompleteEvent := TEvent.Create(nil, True, False, '');
  FReplySentEvent := TEvent.Create(nil, True, False, '');
  FListeningEvent := TEvent.Create(nil, True, False, '');
end;

destructor TOnlineSession.Destroy;
begin
  Stop;
  DoneCriticalSection(FLock);
  FreeAndNil(FListeningEvent);
  FreeAndNil(FReplySentEvent);
  FreeAndNil(FCompleteEvent);
  FreeAndNil(FReadyEvent);
  FreeAndNil(FAuthority);
  inherited Destroy;
end;

procedure TOnlineSession.SetError(const Text: string);
begin
  EnterCriticalSection(FLock);
  try
    FErrorText := Text;
  finally
    LeaveCriticalSection(FLock);
  end;
  if FReadyEvent <> nil then
    FReadyEvent.SetEvent;
  if FCompleteEvent <> nil then
    FCompleteEvent.SetEvent;
end;

function TOnlineSession.CurrentError: WideString;
begin
  EnterCriticalSection(FLock);
  try
    Result := FErrorText;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineSession.FindGuestShip: Cardinal;
var
  I: Integer;
  Ship: TShip;
begin
  Result := 0;
  if (PlayerStar = nil) or (GetPlayer = nil) then
    Exit;
  for I := 0 to PlayerStar.Ships.Count - 1 do
    if TObject(PlayerStar.Ships[I]) is TShip then
    begin
      Ship := TShip(PlayerStar.Ships[I]);
      if (Ship.Id <> GetPlayer.Id) and (Ship.CurrentStar = PlayerStar)
          and not Ship.OrderAbsolute and (Ship.AbsoluteScriptOrder = 0)
          and (Ship.Order in [soMove, soNone])
          and ((Result = 0) or (Ship.Id < Result)) then
        Result := Ship.Id;
    end;
end;

function TOnlineSession.BuildMove(ShipId: Cardinal; var Sequence: Cardinal;
    out Command: TOnlineMove): Boolean;
begin
  Result := False;
  if (GetPlayer = nil) or (Galaxy = nil) or (GetPlayer.CurrentStar = nil)
      or (GetPlayer.CurrentStar.Id <> FStarId)
      or not GetPlayer.InNormalSpace
      or (GetPlayer.AbsoluteScriptOrder <> 0) or GetPlayer.OrderAbsolute
      or not (GetPlayer.Order in [soMove, soNone])
      or (Sequence = High(Cardinal)) then
    Exit;
  Inc(Sequence);
  Command.Turn := Galaxy.CurrentTurn;
  Command.StarId := FStarId;
  Command.ShipId := ShipId;
  Command.Sequence := Sequence;
  if GetPlayer.Order = soMove then
  begin
    Command.Kind := omMove;
    Command.X := GetPlayer.OrderDestination.X;
    Command.Y := GetPlayer.OrderDestination.Y;
  end
  else
  begin
    Command.Kind := omStop;
    Command.X := 0;
    Command.Y := 0;
  end;
  Result := ValidateOnlineMove(Command, Galaxy.CurrentTurn, FStarId,
      ShipId, Sequence - 1);
end;

function TOnlineSession.MakeJoinRequest: TBytes;
begin
  SetLength(Result, 16);
  Result[0] := Ord('R');
  Result[1] := Ord('O');
  Result[2] := Ord('H');
  Result[3] := Ord('1');
  Put32(Result, 4, Cardinal(FTurn));
  Put32(Result, 8, FStarId);
  Put32(Result, 12, FSeed);
end;

function TOnlineSession.AcceptJoin(const Request: TBytes; out Response: TBytes): Boolean;
begin
  Result := False;
  SetLength(Response, 16);
  Response[0] := Ord('R');
  Response[1] := Ord('O');
  Response[2] := Ord('A');
  Response[3] := Ord('1');
  Put32(Response, 4, 1);
  Put32(Response, 8, 0);
  Put32(Response, 12, Cardinal(FTurn));
  if not OnlineSessionHost or (Length(Request) <> 16)
      or not HasMagic(Request, 'ROH1')
      or (Get32(Request, 4) <> Cardinal(FTurn))
      or (Get32(Request, 8) <> FStarId)
      or (Get32(Request, 12) <> FSeed)
      or FJoined then
    Exit;
  FJoined := True;
  Put32(Response, 4, 0);
  Put32(Response, 8, FGuestShipId);
  LogGameMessage(gllInfo, 'online', 'Guest joined; guest ship=' + IntToStr(FGuestShipId));
  Result := True;
end;

function TOnlineSession.MakeTurnRequest(const Command: TOnlineMove): TBytes;
var
  Encoded: TBytes;
  I: Integer;
begin
  Encoded := EncodeOnlineMove(Command);
  SetLength(Result, Length(Encoded) + 4);
  Result[0] := Ord('R');
  Result[1] := Ord('O');
  Result[2] := Ord('Q');
  Result[3] := Ord('1');
  for I := 0 to High(Encoded) do
    Result[I + 4] := Encoded[I];
end;

procedure TOnlineSession.SignalCommitIfReady;
var
  Moves: TOnlineCommittedMoves;
begin
  if FAuthority.TryCommit(Moves) then
  begin
    EnterCriticalSection(FLock);
    try
      FCommittedMoves := Moves;
    finally
      LeaveCriticalSection(FLock);
    end;
    FReadyEvent.SetEvent;
  end;
end;

procedure TOnlineSession.HandleConnection(Data: TSocketStream);
var
  Request: TBytes;
begin
  try
    Request := ReadFrame(Data);
    if HasMagic(Request, 'ROW1') then
      HandleWorldRequest(Data)
    else if HasMagic(Request, 'ROH1') then
      HandleJoin(Data, Request)
    else if HasMagic(Request, 'ROQ1') then
      HandleTurn(Data, Request)
    else
      WriteFrame(Data, MakeErrorFrame(1));
  except
    on E: Exception do
      SetError('Online connection failed: ' + E.Message);
  end;
  Data.Free;
end;

procedure TOnlineSession.HandleJoin(Data: TSocketStream; const Request: TBytes);
var
  Response: TBytes;
begin
  AcceptJoin(Request, Response);
  WriteFrame(Data, Response);
end;

procedure TOnlineSession.HandleWorldRequest(Data: TSocketStream);
var
  Path: string;
  F: TFileStream;
  Total, Index, Chunk: Integer;
  Buffer, Frame: TBytes;
begin
  Path := Trim(GetEnvironmentVariable('RANGERS_ONLINE_WORLD_SAVE'));
  if Path = '' then
    Path := string(GetGameUserDirectory) + 'server-world.sav';
  if not FileExists(Path) then
  begin
    WriteFrame(Data, MakeErrorFrame(6));
    Exit;
  end;
  F := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    Total := F.Size;
    SetLength(Buffer, 65536);
    Index := 0;
    while True do
    begin
      Chunk := F.Read(Buffer[0], Length(Buffer));
      if Chunk <= 0 then
        Break;
      SetLength(Frame, 16 + Chunk);
      Frame[0] := Ord('R');
      Frame[1] := Ord('O');
      Frame[2] := Ord('W');
      Frame[3] := Ord('2');
      Put32(Frame, 4, Cardinal(Total));
      Put32(Frame, 8, Cardinal(Index));
      Put32(Frame, 12, Cardinal(Chunk));
      Move(Buffer[0], Frame[16], Chunk);
      WriteFrame(Data, Frame);
      Inc(Index);
      if Chunk < Length(Buffer) then
        Break;
    end;
    LogGameMessage(gllInfo, 'online', 'World sent: ' + Path + ' (' + IntToStr(Total) + ' bytes)');
  finally
    F.Free;
  end;
end;

procedure TOnlineSession.HandleTurn(Data: TSocketStream; const Request: TBytes);
var
  Encoded, Response: TBytes;
  Command: TOnlineMove;
  Accepted: Boolean;
begin
  if (Length(Request) <> 36) or not FJoined then
  begin
    WriteFrame(Data, MakeErrorFrame(2));
    Exit;
  end;
  SetLength(Encoded, Length(Request) - 4);
  Move(Request[4], Encoded[0], Length(Encoded));
  Accepted := TryDecodeOnlineMove(Encoded, Command)
      and FAuthority.SubmitMove(OnlineGuestPeerId, Command)
      and FAuthority.MarkReady(OnlineGuestPeerId, Command.Turn);
  if not Accepted then
  begin
    // A replay or stale command is rejected without changing the committed batch.
    WriteFrame(Data, MakeErrorFrame(3));
    Exit;
  end;
  LogGameMessage(gllInfo, 'online', 'Command accepted turn=' + IntToStr(Command.Turn)
      + ' ship=' + IntToStr(Command.ShipId) + ' seq=' + IntToStr(Command.Sequence));
  SignalCommitIfReady;
  if FCompleteEvent.WaitFor(INFINITE) <> wrSignaled then
  begin
    WriteFrame(Data, MakeErrorFrame(4));
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    Response := FCompletedSnapshot;
  finally
    LeaveCriticalSection(FLock);
  end;
  if Length(Response) = 0 then
    WriteFrame(Data, MakeErrorFrame(5))
  else
    WriteFrame(Data, Response);
  FReplySentEvent.SetEvent;
end;

function TOnlineSession.Start(out ErrorText: WideString): Boolean;
var
  Role: string;
  BindHost: string;
  PortValue: Integer;
  Socket: TInetSocket;
  Request, Response: TBytes;
begin
  Result := False;
  ErrorText := '';
  Role := LowerCase(Trim(GetEnvironmentVariable('RANGERS_ONLINE_ROLE')));
  if Role = '' then
    Exit(True);
  LogGameMessage(gllInfo, 'online', 'Session init role=' + Role);
  if (Galaxy = nil) or (GetPlayer = nil) or (PlayerStar = nil)
      or not GetPlayer.InNormalSpace or (GetPlayer.CurrentStar <> PlayerStar) then
  begin
    ErrorText := 'Online mode requires a loaded save with the player in normal space.';
    Exit;
  end;
  PortValue := StrToIntDef(GetEnvironmentVariable('RANGERS_ONLINE_PORT'), OnlineDefaultPort);
  if (PortValue < 1) or (PortValue > 65535) then
  begin
    ErrorText := 'RANGERS_ONLINE_PORT must be between 1 and 65535.';
    Exit;
  end;
  FPort := PortValue;
  FStarId := PlayerStar.Id;
  FTurn := Galaxy.CurrentTurn;
  FSeed := Galaxy.GenerationSeed;
  FHostShipId := GetPlayer.Id;
  LogGameMessage(gllInfo, 'online', 'Session context turn=' + IntToStr(FTurn)
      + ' star=' + IntToStr(FStarId) + ' seed=' + IntToStr(FSeed)
      + ' host-ship=' + IntToStr(FHostShipId));
  if Role = 'host' then
  begin
    FGuestShipId := FindGuestShip;
    LogGameMessage(gllInfo, 'online', 'Guest ship selection=' + IntToStr(FGuestShipId));
    if FGuestShipId = 0 then
    begin
      ErrorText := 'The current star has no second controllable ship for the guest.';
      Exit;
    end;
    if not FAuthority.RegisterPeer(OnlineHostPeerId, FHostShipId)
        or not FAuthority.RegisterPeer(OnlineGuestPeerId, FGuestShipId)
        or not FAuthority.BeginTurn(FTurn, FStarId) then
    begin
      ErrorText := 'Could not initialize the authoritative turn.';
      Exit;
    end;
    OnlineSessionHost := True;
    OnlineSessionShipId := FHostShipId;
    BindHost := Trim(GetEnvironmentVariable('RANGERS_ONLINE_BIND'));
    if BindHost = '' then
      BindHost := '127.0.0.1';
    FHostName := BindHost;
    FListener := TOnlineListener.Create(Self, BindHost, FPort);
    OnlineSessionActive := True;
    FListener.Start;
    if FListeningEvent.WaitFor(5000) <> wrSignaled then
    begin
      ErrorText := 'Timed out starting the local online server.';
      Stop;
      Exit;
    end;
  end
  else if Role = 'client' then
  begin
    FHostName := Trim(GetEnvironmentVariable('RANGERS_ONLINE_HOST'));
    if FHostName = '' then
      FHostName := '127.0.0.1';
    try
      Socket := TInetSocket.Create(FHostName, FPort);
      try
        Request := MakeJoinRequest;
        WriteFrame(Socket, Request);
        Response := ReadFrame(Socket);
      finally
        Socket.Free;
      end;
      if (Length(Response) <> 16) or not HasMagic(Response, 'ROA1')
          or (Get32(Response, 4) <> 0)
          or (Get32(Response, 12) <> Cardinal(FTurn)) then
      begin
        ErrorText := 'The server rejected the loaded save or could not assign a ship.';
        Exit;
      end;
      FGuestShipId := Get32(Response, 8);
      if FGuestShipId = 0 then
      begin
        ErrorText := 'The server assigned an invalid ship.';
        Exit;
      end;
      OnlineSessionHost := False;
      OnlineSessionShipId := FGuestShipId;
      OnlineSessionActive := True;
    except
      on E: Exception do
      begin
        ErrorText := 'Could not join online server: ' + E.Message;
        Exit;
      end;
    end;
  end
  else
  begin
    ErrorText := 'RANGERS_ONLINE_ROLE must be host or client.';
    Exit;
  end;
  OnlineSnapshotCaptureEnabled := True;
  if OnlineSessionHost then
    LogGameMessage(gllInfo, 'online', 'Session start role=host port=' + IntToStr(FPort)
        + ' ship=' + IntToStr(FHostShipId) + ' guest-ship=' + IntToStr(FGuestShipId))
  else
    LogGameMessage(gllInfo, 'online', 'Session start role=client host=' + FHostName + ':'
        + IntToStr(FPort) + ' ship=' + IntToStr(FGuestShipId));
  Result := True;
end;

function TOnlineSession.BeginHostTurn(out ErrorText: WideString): Boolean;
var
  Command: TOnlineMove;
begin
  Result := False;
  ErrorText := '';
  if not OnlineSessionActive or not OnlineSessionHost or not FJoined then
  begin
    ErrorText := 'The authoritative session is waiting for its guest to join.';
    Exit;
  end;
  if not FAuthority.IsPeerReady(OnlineGuestPeerId) then
  begin
    ErrorText := 'Waiting for the guest to end its turn.';
    Exit;
  end;
  if not BuildMove(FHostShipId, FHostSequence, Command) then
  begin
    ErrorText := 'This online slice accepts normal space movement and stop orders.';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    FErrorText := '';
  finally
    LeaveCriticalSection(FLock);
  end;
  FReadyEvent.ResetEvent;
  FCompleteEvent.ResetEvent;
  FReplySentEvent.ResetEvent;
  if not FAuthority.SubmitMove(OnlineHostPeerId, Command)
      or not FAuthority.MarkReady(OnlineHostPeerId, Command.Turn) then
  begin
    ErrorText := 'The host command was rejected by the turn authority.';
    Exit;
  end;
  SignalCommitIfReady;
  if FReadyEvent.WaitFor(INFINITE) <> wrSignaled then
  begin
    ErrorText := CurrentError;
    Exit;
  end;
  ErrorText := CurrentError;
  if ErrorText <> '' then
    Exit;
  OnlineTurnInProgress := True;
  Result := True;
end;

function TOnlineSession.SubmitClientTurn(out ErrorText: WideString): Boolean;
var
  Command: TOnlineMove;
begin
  Result := False;
  ErrorText := '';
  if not OnlineSessionActive or OnlineSessionHost then
  begin
    ErrorText := 'The online client is not connected.';
    Exit;
  end;
  if FClientThread <> nil then
  begin
    ErrorText := 'Waiting for the previous turn reply.';
    Exit;
  end;
  if not BuildMove(FGuestShipId, FGuestSequence, Command) then
  begin
    ErrorText := 'This online slice accepts normal space movement and stop orders.';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    FClientDone := False;
    FClientError := '';
    SetLength(FClientSnapshot, 0);
  finally
    LeaveCriticalSection(FLock);
  end;
  FClientThread := TOnlineClientTurnThread.Create(Self, FHostName, FPort, Command);
  FClientThread.Start;
  LogGameMessage(gllInfo, 'online', 'Client turn queued; turn=' + IntToStr(Command.Turn)
      + ' ship=' + IntToStr(Command.ShipId) + ' seq=' + IntToStr(Command.Sequence));
  Result := True;
end;

procedure TOnlineSession.SetClientTurnResult(const Data: TBytes; const Error: string);
begin
  EnterCriticalSection(FLock);
  try
    FClientSnapshot := Data;
    FClientError := Error;
    FClientDone := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineSession.PollClientTurn(out ErrorText: WideString): Integer;
var
  Done: Boolean;
  Error: string;
  Data: TBytes;
begin
  ErrorText := '';
  EnterCriticalSection(FLock);
  try
    Done := FClientDone;
    Error := FClientError;
    Data := FClientSnapshot;
  finally
    LeaveCriticalSection(FLock);
  end;
  if not Done then
    Exit(0);
  if FClientThread <> nil then
  begin
    FClientThread.WaitFor;
    FreeAndNil(FClientThread);
  end;
  if Error <> '' then
  begin
    ErrorText := Error;
    Exit(-1);
  end;
  if not ApplySnapshot(Data) then
  begin
    ErrorText := 'The server returned an invalid turn snapshot.';
    Exit(-1);
  end;
  LogGameMessage(gllInfo, 'online', 'Client turn applied; turn=' + IntToStr(FTurn));
  Result := 1;
end;

constructor TOnlineClientTurnThread.Create(Session: TOnlineSession; const Host: string;
    Port: Word; const Command: TOnlineMove);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FSession := Session;
  FHost := Host;
  FPort := Port;
  FCommand := Command;
end;

procedure TOnlineClientTurnThread.Execute;
var
  Socket: TInetSocket;
  Request, Response: TBytes;
begin
  try
    Socket := TInetSocket.Create(FHost, FPort);
    try
      Request := FSession.MakeTurnRequest(FCommand);
      WriteFrame(Socket, Request);
      Response := ReadFrame(Socket);
    finally
      Socket.Free;
    end;
    if HasMagic(Response, 'ROE1') then
      FSession.SetClientTurnResult(nil, 'The server rejected this command or replay packet.')
    else
      FSession.SetClientTurnResult(Response, '');
  except
    on E: Exception do
      FSession.SetClientTurnResult(nil, 'Online turn failed: ' + E.Message);
  end;
end;

function TOnlineSession.ApplySnapshot(const Data: TBytes): Boolean;
var
  Snapshot: TOnlineTurnState;
  Star: TStar;
  I, J: Integer;
  Ship: TShip;
begin
  Result := False;
  if not TryDecodeOnlineTurn(Data, Snapshot) or (Galaxy = nil)
      or (Snapshot.StarId <> FStarId) or (Snapshot.Turn <> FTurn + 1) then
    Exit;
  Star := Galaxy.IdToStar(Snapshot.StarId);
  if Star = nil then
    Exit;
  for I := 0 to Star.Ships.Count - 1 do
    if TObject(Star.Ships[I]) is TShip then
    begin
      Ship := TShip(Star.Ships[I]);
      for J := 0 to High(Snapshot.Ships) do
        if Snapshot.Ships[J].ShipId = Ship.Id then
          Break;
      if (J <= High(Snapshot.Ships)) and (Snapshot.Ships[J].ShipId = Ship.Id) then
      begin
        Ship.Position.X := Snapshot.Ships[J].X;
        Ship.Position.Y := Snapshot.Ships[J].Y;
        Ship.Order := TShipOrder(Snapshot.Ships[J].Order);
        Ship.OrderDestination.X := Snapshot.Ships[J].DestinationX;
        Ship.OrderDestination.Y := Snapshot.Ships[J].DestinationY;
        if Ship.Graphic <> nil then
          Ship.Graphic.Position := Ship.Position;
      end;
    end;
  Galaxy.CurrentTurn := Snapshot.Turn;
  FTurn := Snapshot.Turn;
  Result := True;
end;

function TOnlineSession.ApplyMoves: Integer;
var
  Moves: TOnlineCommittedMoves;
begin
  Result := 0;
  EnterCriticalSection(FLock);
  try
    Moves := FCommittedMoves;
  finally
    LeaveCriticalSection(FLock);
  end;
  Result := ApplyOnlineMoveBatch(PlayerStar, Galaxy.CurrentTurn, Moves);
end;

function TOnlineSession.MoveCount: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Result := Length(FCommittedMoves);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TOnlineSession.StatusText: WideString;
var
  RoleText, JoinText, ProgressText: WideString;
  ServerText: WideString;
begin
  if OnlineSessionHost then
    RoleText := 'host'
  else
    RoleText := 'client';
  ServerText := FHostName + ':' + IntToStr(FPort);
  if FJoined or not OnlineSessionHost then
    JoinText := 'connected'
  else
    JoinText := 'waiting for guest';
  if OnlineTurnInProgress then
    ProgressText := 'yes'
  else
    ProgressText := 'no';
  Result :=
      'Online build: FPC port' + #13#10 +
      'Role: ' + RoleText + #13#10 +
      'Server: ' + ServerText + #13#10 +
      'State: ' + JoinText + #13#10 +
      'Session turn: ' + IntToStr(FTurn) + #13#10 +
      'Star id: ' + IntToStr(FStarId) + '  seed: ' + IntToStr(FSeed) + #13#10 +
      'Host ship: ' + IntToStr(FHostShipId) + '  guest ship: ' + IntToStr(FGuestShipId) + #13#10 +
      'Sequences: host ' + IntToStr(FHostSequence) + ' / guest ' + IntToStr(FGuestSequence) + #13#10 +
      'Committed moves: ' + IntToStr(MoveCount) + #13#10 +
      'Turn in progress: ' + ProgressText;
end;

procedure TOnlineSession.CompleteHostTurn(out ErrorText: WideString);
var
  Snapshot: TOnlineTurnState;
  Encoded: TBytes;
  NewTurn: Integer;
begin
  ErrorText := '';
  if not OnlineSessionActive or not OnlineSessionHost or not OnlineTurnInProgress then
  begin
    ErrorText := 'No authoritative online turn is active.';
    Exit;
  end;
  if not CopyLatestOnlineTurn(Snapshot) or (Snapshot.Turn <> Galaxy.CurrentTurn)
      or (Snapshot.StarId <> FStarId) then
  begin
    ErrorText := 'The server could not capture the completed turn.';
    FCompleteEvent.SetEvent;
    OnlineTurnInProgress := False;
    Exit;
  end;
  try
    Encoded := EncodeOnlineTurn(Snapshot);
  except
    on E: Exception do
    begin
      ErrorText := 'The server snapshot is invalid: ' + E.Message;
      FCompleteEvent.SetEvent;
      OnlineTurnInProgress := False;
      Exit;
    end;
  end;
  EnterCriticalSection(FLock);
  try
    FCompletedSnapshot := Encoded;
  finally
    LeaveCriticalSection(FLock);
  end;
  FCompleteEvent.SetEvent;
  if FReplySentEvent.WaitFor(15000) <> wrSignaled then
    ErrorText := 'The guest did not receive the completed turn.';
  NewTurn := Galaxy.CurrentTurn;
  if not FAuthority.CompleteTurn(NewTurn) then
  begin
    if ErrorText = '' then
      ErrorText := 'The turn authority could not close the committed turn.';
  end
  else if not FAuthority.BeginTurn(NewTurn, FStarId) and (ErrorText = '') then
    ErrorText := 'The turn authority could not open the next turn.';
  FTurn := NewTurn;
  EnterCriticalSection(FLock);
  try
    SetLength(FCommittedMoves, 0);
    SetLength(FCompletedSnapshot, 0);
    FErrorText := '';
  finally
    LeaveCriticalSection(FLock);
  end;
  OnlineTurnInProgress := False;
  FReadyEvent.ResetEvent;
  FCompleteEvent.ResetEvent;
  FReplySentEvent.ResetEvent;
  LogGameMessage(gllInfo, 'online', 'Host turn completed; turn=' + IntToStr(NewTurn));
end;

procedure TOnlineSession.Stop;
begin
  if OnlineSessionActive then
    LogGameMessage(gllInfo, 'online', 'Session stopped');
  OnlineSessionActive := False;
  if FClientThread <> nil then
  begin
    FClientThread.FreeOnTerminate := True;
    FClientThread.Terminate;
    FClientThread := nil;
  end;
  OnlineSessionHost := False;
  OnlineTurnInProgress := False;
  OnlineSessionShipId := 0;
  OnlineSnapshotCaptureEnabled := False;
  if FReadyEvent <> nil then
    FReadyEvent.SetEvent;
  if FCompleteEvent <> nil then
    FCompleteEvent.SetEvent;
  if FListener <> nil then
  begin
    FListener.Stop;
    FListener.WaitFor;
    FreeAndNil(FListener);
  end;
end;

function ShouldSuppressLocalTurnSimulation: Boolean;
begin
  Result := OnlineSessionActive and (not OnlineSessionHost or not OnlineTurnInProgress);
end;

function TryStartOnlineSession(out ErrorText: WideString): Boolean;
begin
  ErrorText := '';
  if Session <> nil then
    StopOnlineSession;
  Session := TOnlineSession.Create;
  try
    if Session.Start(ErrorText) then
    begin
      if not OnlineSessionActive then
        FreeAndNil(Session);
      Exit(True);
    end;
  except
    on E: Exception do
      ErrorText := 'Could not start online mode: ' + E.Message;
  end;
  if Session <> nil then
  begin
    Session.Stop;
    FreeAndNil(Session);
  end;
  OnlineSessionActive := False;
  OnlineSessionHost := False;
  OnlineTurnInProgress := False;
  OnlineSessionShipId := 0;
  OnlineSnapshotCaptureEnabled := False;
  if ErrorText <> '' then
    LogGameMessage(gllWarning, 'online', 'Session start failed: ' + UTF8Encode(ErrorText))
  else
    LogGameMessage(gllWarning, 'online', 'Session start failed without a reason');
  Result := False;
end;

procedure StopOnlineSession;
begin
  if Session <> nil then
    FreeAndNil(Session);
  OnlineSessionActive := False;
  OnlineSessionHost := False;
  OnlineTurnInProgress := False;
  OnlineSessionShipId := 0;
  OnlineSnapshotCaptureEnabled := False;
end;

function BeginOnlineHostTurn(out ErrorText: WideString): Boolean;
begin
  Result := (Session <> nil) and Session.BeginHostTurn(ErrorText);
end;

function SubmitOnlineClientTurn(out ErrorText: WideString): Boolean;
begin
  Result := (Session <> nil) and Session.SubmitClientTurn(ErrorText);
end;

function ApplyCommittedOnlineMoves: Integer;
begin
  if Session = nil then
    Result := 0
  else
    Result := Session.ApplyMoves;
end;

function CommittedOnlineMoveCount: Integer;
begin
  if Session = nil then
    Result := 0
  else
    Result := Session.MoveCount;
end;

procedure CompleteOnlineHostTurn(out ErrorText: WideString);
begin
  if Session <> nil then
    Session.CompleteHostTurn(ErrorText)
  else
    ErrorText := 'The online session has ended.';
end;

function PollOnlineClientTurn(out ErrorText: WideString): Integer;
begin
  if Session = nil then
  begin
    ErrorText := 'The online session has ended.';
    Exit(-1);
  end;
  Result := Session.PollClientTurn(ErrorText);
end;

function OnlineSessionStatusText: WideString;
begin
  if not OnlineSessionActive or (Session = nil) then
    Result :=
        'Online session: offline (single-player)' + #13#10 +
        'Start a client with RANGERS_ONLINE_ROLE=host or client'
  else
    Result := Session.StatusText;
end;

initialization
  OnlineSessionActive := False;
  OnlineSessionHost := False;
  OnlineTurnInProgress := False;
  OnlineSessionShipId := 0;

finalization
  StopOnlineSession;

end.
