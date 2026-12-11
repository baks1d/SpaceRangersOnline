unit OnlineWorldFetch;

{$I GameOptions.inc}

interface

uses
  SysUtils;

// Downloads the authoritative server world save over the framed TCP protocol
// (ROW1 request, ROW2 chunks) and stores it as a regular game save.
function FetchWorldFromServer(const Host: string; Port: Word;
    const OutPath: string; ConnectTimeoutMs: Integer; out ErrorText: string): Boolean;

implementation

uses
  Classes,
  GameDiagnostics,
  ssockets;

const
  MaxFrameBytes = 200000;
  RequestMagic = 'ROW1';
  ChunkMagic = 'ROW2';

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

procedure ReadExact(Stream: TStream; var Data; Count: Integer);
var
  Offset, ReadCount: Integer;
begin
  Offset := 0;
  while Offset < Count do
  begin
    ReadCount := Stream.Read((PByte(@Data) + Offset)^, Count - Offset);
    if ReadCount <= 0 then
      raise EReadError.Create('World fetch: peer disconnected');
    Inc(Offset, ReadCount);
  end;
end;

function ReadFrame(Stream: TStream): TBytes;
var
  Header: array[0..3] of Byte;
  Size: Cardinal;
begin
  ReadExact(Stream, Header, SizeOf(Header));
  Size := Cardinal(Header[0]) or (Cardinal(Header[1]) shl 8)
      or (Cardinal(Header[2]) shl 16) or (Cardinal(Header[3]) shl 24);
  if (Size = 0) or (Size > MaxFrameBytes) then
    raise EReadError.Create('World fetch: invalid frame size');
  SetLength(Result, Size);
  ReadExact(Stream, Result[0], Size);
end;

procedure WriteFrame(Stream: TStream; const Data: TBytes);
var
  Header: array[0..3] of Byte;
  Size: Cardinal;
begin
  Size := Length(Data);
  Header[0] := Byte(Size);
  Header[1] := Byte(Size shr 8);
  Header[2] := Byte(Size shr 16);
  Header[3] := Byte(Size shr 24);
  Stream.WriteBuffer(Header, SizeOf(Header));
  Stream.WriteBuffer(Data[0], Length(Data));
end;

function FetchWorldFromServer(const Host: string; Port: Word;
    const OutPath: string; ConnectTimeoutMs: Integer; out ErrorText: string): Boolean;
var
  Socket: TInetSocket;
  Request, Frame, Data: TBytes;
  Index, ChunkSize, Total, Attempts: Integer;
  Received: Int64;
  Output: TFileStream;
  StartedAt: Cardinal;
begin
  Result := False;
  ErrorText := '';
  Request := nil;
  SetLength(Request, 8);
  Move(RequestMagic[1], Request[0], 4);
  Put32(Request, 4, 1);

  Socket := nil;
  Attempts := 0;
  StartedAt := GetTickCount;
  while True do
  begin
    Inc(Attempts);
    try
      Socket := TInetSocket.Create(Host, Port);
      Break;
    except
      on E: Exception do
      begin
        Socket := nil;
        if (GetTickCount - StartedAt) >= Cardinal(ConnectTimeoutMs) then
        begin
          ErrorText := 'World fetch: cannot connect to ' + Host + ':' + IntToStr(Port)
              + ' (' + E.Message + ')';
          Exit;
        end;
        Sleep(500);
      end;
    end;
  end;

  try
    WriteFrame(Socket, Request);
    Received := 0;
    Total := -1;
    Output := TFileStream.Create(OutPath, fmCreate);
    try
      while True do
      begin
        Frame := ReadFrame(Socket);
        if (Length(Frame) >= 8) and (Frame[0] = Ord('R')) and (Frame[1] = Ord('O'))
            and (Frame[2] = Ord('E')) and (Frame[3] = Ord('1')) then
        begin
          ErrorText := 'World fetch: server error ' + IntToStr(Get32(Frame, 4));
          Exit;
        end;
        if (Length(Frame) < 16) or (Frame[0] <> Ord('R')) or (Frame[1] <> Ord('O'))
            or (Frame[2] <> Ord('W')) or (Frame[3] <> Ord('2')) then
        begin
          ErrorText := 'World fetch: unexpected frame';
          Exit;
        end;
        Index := Integer(Get32(Frame, 8));
        ChunkSize := Integer(Get32(Frame, 12));
        if Total < 0 then
          Total := Integer(Get32(Frame, 4));
        if (ChunkSize <= 0) or (Length(Frame) < 16 + ChunkSize) then
        begin
          ErrorText := 'World fetch: invalid chunk';
          Exit;
        end;
        Output.WriteBuffer(Frame[16], ChunkSize);
        Inc(Received, ChunkSize);
        if Received >= Total then
          Break;
      end;
    finally
      Output.Free;
    end;
    Result := True;
    LogGameMessage(gllInfo, 'online', 'World fetched from ' + Host + ':' + IntToStr(Port)
        + ' to ' + OutPath + ' (' + IntToStr(Received) + ' bytes)');
  except
    on E: Exception do
    begin
      ErrorText := 'World fetch failed: ' + E.Message;
      Result := False;
    end;
  end;
  Socket.Free;
end;

end.
