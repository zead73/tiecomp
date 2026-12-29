unit tcsock;

{ The control socket: a unix stream socket, one per display, carrying text
  lines. The server side never blocks; the client side is shared with the
  panel and gives up after a short timeout. }

{$mode objfpc}{$H+}

interface

uses
  ctypes, SysUtils, BaseUnix, Sockets;

const
  MaxClients = 8;
  MaxLine = 1024;

type
  THandler = function(const Line: string): string of object;

  TServer = class
  private
    FPath: string;
    FListen: cint;
    FHandler: THandler;
    FClients: array[0..MaxClients - 1] of record
      Fd: cint;
      Buf: string;
    end;
    procedure Drop(I: Integer);
    procedure Read(I: Integer);
  public
    constructor Create(const Path: string; Handler: THandler);
    destructor Destroy; override;
    function Listening: Boolean;
    procedure AddFds(var Fds: TFDSet; var MaxFd: cint);
    procedure Service;
  end;

{ '' if there is nowhere safe to put it }
function SocketPath: string;
{ Sends one command; False if no server answered in time }
function Request(const Path, Line: string; out Reply: string; TimeoutMs: Integer = 500): Boolean;

implementation

const
  NoSignal = $4000;    { MSG_NOSIGNAL: a vanished peer must not raise SIGPIPE }
  DontWait = $40;      { MSG_DONTWAIT }

type
  TUnixAddr = record
    Family: Word;
    Path: array[0..107] of Char;
  end;

function SocketPath: string;
var
  Dir, Disp, Clean: string;
  I, Colon, Dot: Integer;
begin
  Result := GetEnvironmentVariable('TIECOMP_SOCKET');
  if Result <> '' then Exit;
  Dir := GetEnvironmentVariable('XDG_RUNTIME_DIR');
  if Dir = '' then Exit('');
  Disp := GetEnvironmentVariable('DISPLAY');
  { ":0" and ":0.0" are the same display }
  Colon := LastDelimiter(':', Disp);
  Dot := LastDelimiter('.', Disp);
  if (Colon > 0) and (Dot > Colon) then SetLength(Disp, Dot - 1);
  Clean := '';
  for I := 1 to Length(Disp) do
    if Disp[I] in ['a'..'z', 'A'..'Z', '0'..'9', ':', '.', '-'] then Clean := Clean + Disp[I]
    else Clean := Clean + '_';
  Result := Dir + '/tiecomp-' + Clean + '.sock';
end;

function MakeAddr(const Path: string; out Addr: TUnixAddr): Boolean;
begin
  FillChar(Addr, SizeOf(Addr), 0);
  if (Path = '') or (Length(Path) > High(Addr.Path)) then Exit(False);
  Addr.Family := AF_UNIX;
  Move(Path[1], Addr.Path[0], Length(Path));
  Result := True;
end;

procedure NonBlocking(Fd: cint);
begin
  FpFcntl(Fd, F_SETFL, FpFcntl(Fd, F_GETFL) or O_NONBLOCK);
  FpFcntl(Fd, F_SETFD, 1);    { close on exec }
end;

{ The caller must already own the display's compositor selection: that is what
  makes it safe to remove a socket file left behind. }
constructor TServer.Create(const Path: string; Handler: THandler);
var
  Addr: TUnixAddr;
  I: Integer;
  Old: TMode;
  Bound: Boolean;
begin
  FHandler := Handler;
  FPath := Path;
  FListen := -1;
  for I := 0 to MaxClients - 1 do FClients[I].Fd := -1;
  if not MakeAddr(Path, Addr) then Exit;
  FListen := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if FListen < 0 then Exit;
  FpUnlink(Path);
  Old := FpUmask(&177);    { owner only, from the moment it exists }
  Bound := fpBind(FListen, PSockAddr(@Addr), SizeOf(Addr)) = 0;
  FpUmask(Old);
  if not Bound or (fpListen(FListen, MaxClients) <> 0) then
  begin
    FpClose(FListen);
    FListen := -1;
    Exit;
  end;
  NonBlocking(FListen);
end;

destructor TServer.Destroy;
var
  I: Integer;
begin
  for I := 0 to MaxClients - 1 do Drop(I);
  if FListen >= 0 then
  begin
    FpClose(FListen);
    FpUnlink(FPath);
  end;
  inherited;
end;

function TServer.Listening: Boolean;
begin
  Result := FListen >= 0;
end;

procedure TServer.Drop(I: Integer);
begin
  if FClients[I].Fd >= 0 then FpClose(FClients[I].Fd);
  FClients[I].Fd := -1;
  FClients[I].Buf := '';
end;

procedure TServer.AddFds(var Fds: TFDSet; var MaxFd: cint);
var
  I: Integer;

  procedure Add(Fd: cint);
  begin
    if Fd < 0 then Exit;
    fpFD_SET(Fd, Fds);
    if Fd > MaxFd then MaxFd := Fd;
  end;

begin
  Add(FListen);
  for I := 0 to MaxClients - 1 do Add(FClients[I].Fd);
end;

procedure TServer.Read(I: Integer);
var
  Chunk: array[0..511] of Char;
  Got, P: Integer;
  S, Line, Reply: string;
begin
  Got := fpRecv(FClients[I].Fd, @Chunk, SizeOf(Chunk), DontWait);
  if Got < 0 then
  begin
    if (SocketError <> ESysEAGAIN) and (SocketError <> ESysEINTR) then Drop(I);
    Exit;
  end;
  if Got = 0 then
  begin
    Drop(I);
    Exit;
  end;
  SetString(S, PChar(@Chunk), Got);
  FClients[I].Buf := FClients[I].Buf + S;
  repeat
    P := Pos(#10, FClients[I].Buf);
    if P = 0 then Break;
    Line := Copy(FClients[I].Buf, 1, P - 1);
    Delete(FClients[I].Buf, 1, P);
    Reply := FHandler(Line);
    { replies are small: one that does not fit means the peer is not reading }
    if fpSend(FClients[I].Fd, @Reply[1], Length(Reply), NoSignal or DontWait) <> Length(Reply) then
    begin
      Drop(I);
      Exit;
    end;
  until False;
  if Length(FClients[I].Buf) > MaxLine then Drop(I);
end;

procedure TServer.Service;
var
  Fd: cint;
  I: Integer;
  Placed: Boolean;
begin
  if FListen < 0 then Exit;
  repeat
    Fd := fpAccept(FListen, nil, nil);
    if Fd < 0 then Break;
    NonBlocking(Fd);
    Placed := False;
    for I := 0 to MaxClients - 1 do
      if FClients[I].Fd < 0 then
      begin
        FClients[I].Fd := Fd;
        Placed := True;
        Break;
      end;
    if not Placed then
    begin
      { full: make room by dropping the first, so idle peers cannot lock us out }
      Drop(0);
      FClients[0].Fd := Fd;
    end;
  until False;
  for I := 0 to MaxClients - 1 do
    if FClients[I].Fd >= 0 then Read(I);
end;

function Request(const Path, Line: string; out Reply: string; TimeoutMs: Integer): Boolean;
var
  Fd: cint;
  Addr: TUnixAddr;
  Time: TTimeVal;
  Chunk: array[0..1023] of Char;
  Got: Integer;
  Msg, S: string;

  { the reply is complete once its last line is "ok" or "err ..." }
  function Complete: Boolean;
  var
    P: Integer;
    Last: string;
  begin
    if (Reply = '') or (Reply[Length(Reply)] <> #10) then Exit(False);
    P := Length(Reply) - 1;
    while (P > 0) and (Reply[P] <> #10) do Dec(P);
    Last := Copy(Reply, P + 1, Length(Reply) - P - 1);
    Result := (Last = 'ok') or (Copy(Last, 1, 4) = 'err ');
  end;

begin
  Reply := '';
  Result := False;
  if not MakeAddr(Path, Addr) then Exit;
  Fd := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if Fd < 0 then Exit;
  try
    Time.tv_sec := TimeoutMs div 1000;
    Time.tv_usec := (TimeoutMs mod 1000) * 1000;
    fpSetSockOpt(Fd, SOL_SOCKET, SO_RCVTIMEO, @Time, SizeOf(Time));
    fpSetSockOpt(Fd, SOL_SOCKET, SO_SNDTIMEO, @Time, SizeOf(Time));
    if fpConnect(Fd, PSockAddr(@Addr), SizeOf(Addr)) <> 0 then Exit;
    Msg := Line + #10;
    if fpSend(Fd, @Msg[1], Length(Msg), NoSignal) <> Length(Msg) then Exit;
    repeat
      Got := fpRecv(Fd, @Chunk, SizeOf(Chunk), 0);
      if Got <= 0 then Exit;
      SetString(S, PChar(@Chunk), Got);
      Reply := Reply + S;
    until Complete;
    Result := True;
  finally
    FpClose(Fd);
  end;
end;

end.
