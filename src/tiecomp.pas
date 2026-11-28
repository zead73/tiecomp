program tiecomp;

{ tiecomp: an X11 compositor. Draws the screen with ARGB and shaped windows,
  vsync, fullscreen bypass and focus opacity, adjusted live over a socket.

    tiecomp                    run as the compositor
    tiecomp --msg COMMAND...   send one command to the running one
    tiecomp --version }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, Math, BaseUnix, x, xlib, tcxext, tcwins, tcrender, tclog,
  tcconf, tcsock;

const
  Version = '0.2.0';
  BypassDelay = 300;       { ms a window must stay fullscreen before unredirecting }
  WatchdogSeconds = 5;     { SIGALRM kills a hung compositor, freeing the screen }

type
  TApp = class
    Dpy: PDisplay;
    Scr: cint;
    Root, Owner: TWindow;
    CmAtom: TAtom;
    Width, Height: Integer;
    DamageBase, ShapeBase: cint;
    Wins: TWinList;
    Render: TRenderer;
    Dirty: Boolean;
    Redirected: Boolean;
    FullSince: QWord;      { 0 = nothing fullscreen on top }
    Server: TServer;
    ActiveAtom, ClientsAtom: TAtom;
    ActiveTop: TWindow;    { root child holding the focused window }
    FocusStale: Boolean;
    function OnCommand(const Line: string): string;
    procedure UpdateOpacity;
    procedure Start;
    procedure Forget(W: TWin);
    procedure Handle(var Ev: TXEvent);
    function TopIsFullscreen: Boolean;
    procedure UpdateBypass;
    procedure Run;
    procedure Stop;
  end;

var
  Quit: Boolean = False;

procedure OnSignal(Sig: cint); cdecl;
begin
  Quit := True;
end;

{ Windows vanish between an event and our request about them, so errors are
  routine here and never fatal. }
function OnXError(D: PDisplay; E: PXErrorEvent): cint; cdecl;
var
  Buf: array[0..127] of Char;
begin
  XGetErrorText(D, E^.error_code, @Buf[0], SizeOf(Buf));
  Debug(Format('X error %d: %s (request %d.%d)', [E^.error_code, StrPas(@Buf[0]), E^.request_code, E^.minor_code]));
  Result := 0;
end;

procedure TApp.Forget(W: TWin);
begin
  Render.Forget(W);
end;

function TApp.OnCommand(const Line: string): string;
var
  Changed: Boolean;
begin
  Result := Command(Line, Changed);
  if Changed then Dirty := True;
end;

{ Resolves each visible window's opacity, which painting and the fullscreen
  test both go by. }
procedure TApp.UpdateOpacity;
var
  I, Format: cint;
  W: TWin;
  AType: TAtom;
  N, After: culong;
  Data: PByte;
  Active: TWindow;
begin
  if FocusStale then
  begin
    FocusStale := False;
    Active := None;
    Data := nil;
    if (XGetWindowProperty(Dpy, Root, ActiveAtom, 0, 1, False, AnyPropertyType, @AType, @Format, @N, @After,
        @Data) = Success) and (Data <> nil) then
    begin
      if (Format = 32) and (N = 1) then Active := PCULong(Data)^;
      XFree(Data);
    end;
    ActiveTop := Wins.TopLevelOf(Active);
  end;
  for I := 0 to Wins.Count - 1 do
  begin
    W := Wins.At(I);
    if W.InputOnly or not W.Mapped then Continue;
    if W.KindStale then Wins.RefreshKind(W);
    if not W.Fades then W.Opacity := 1
    else if W.Id = ActiveTop then W.Opacity := Values[siActiveOpacity]
    else W.Opacity := Values[siInactiveOpacity];
  end;
end;

procedure TApp.Start;
var
  Base, Err, Major, Minor: cint;
  Name: string;
begin
  Dpy := XOpenDisplay(nil);
  if Dpy = nil then Die('cannot open display');
  Scr := DefaultScreen(Dpy);
  Root := RootWindow(Dpy, Scr);
  Width := DisplayWidth(Dpy, Scr);
  Height := DisplayHeight(Dpy, Scr);
  XSetErrorHandler(@OnXError);

  if XCompositeQueryExtension(Dpy, @Base, @Err) = 0 then Die('no Composite extension');
  Major := 0; Minor := 4;
  XCompositeQueryVersion(Dpy, @Major, @Minor);
  if (Major = 0) and (Minor < 3) then Die('Composite 0.3 or newer is needed');
  if XDamageQueryExtension(Dpy, @DamageBase, @Err) = 0 then Die('no Damage extension');
  if XShapeQueryExtension(Dpy, @ShapeBase, @Err) = 0 then Die('no Shape extension');
  Major := 5; Minor := 0;
  if XFixesQueryVersion(Dpy, @Major, @Minor) = 0 then Die('no XFixes extension');

  { one compositor per screen: never push out a running one }
  Name := '_NET_WM_CM_S' + IntToStr(Scr);
  CmAtom := XInternAtom(Dpy, PChar(Name), False);
  if XGetSelectionOwner(Dpy, CmAtom) <> None then Die('another compositor is running (' + Name + ' is owned)');
  Owner := XCreateSimpleWindow(Dpy, Root, -10, -10, 1, 1, 0, 0, 0);
  XStoreName(Dpy, Owner, 'tiecomp');
  XSetSelectionOwner(Dpy, CmAtom, Owner, CurrentTime);
  if XGetSelectionOwner(Dpy, CmAtom) <> Owner then Die('cannot own ' + Name);

  XCompositeRedirectSubwindows(Dpy, Root, CompositeRedirectManual);
  Redirected := True;
  Render := TRenderer.Create(Dpy, Width, Height);
  Wins := TWinList.Create(Dpy, Root, @Forget);
  XSelectInput(Dpy, Root, SubstructureNotifyMask or StructureNotifyMask or PropertyChangeMask);
  Wins.Scan;
  ActiveAtom := XInternAtom(Dpy, '_NET_ACTIVE_WINDOW', False);
  ClientsAtom := XInternAtom(Dpy, '_NET_CLIENT_LIST', False);
  FocusStale := True;
  Dirty := True;
  LoadConfig;
  { only now that this display is ours may a leftover socket be replaced }
  Server := TServer.Create(SocketPath, @OnCommand);
  if not Server.Listening then Log('no control socket (is XDG_RUNTIME_DIR set?)');
  Log(Format('%s running on %dx%d', [Version, Width, Height]));
end;

procedure TApp.Handle(var Ev: TXEvent);
var
  W: TWin;
  Id: TWindow;
begin
  if Ev._type = DamageBase + XDamageNotify then
  begin
    W := Wins.Find(PXDamageNotifyEvent(@Ev)^.drawable);
    if W <> nil then
    begin
      W.TexStale := True;
      if W.Mapped then Dirty := True;
      { while bypassed nothing is painted, so re-arm the report here }
      if not Redirected then XDamageSubtract(Dpy, W.Damage, None, None);
    end;
    Exit;
  end;
  if Ev._type = ShapeBase + ShapeNotify then
  begin
    W := Wins.Find(PXShapeEvent(@Ev)^.window);
    if (W <> nil) and (PXShapeEvent(@Ev)^.kind = ShapeBounding) then
    begin
      W.ShapeStale := True;
      Dirty := True;
    end;
    Exit;
  end;
  case Ev._type of
    CreateNotify:
      if (Ev.xcreatewindow.parent = Root) and (Ev.xcreatewindow.window <> Owner) then
        Wins.Add(Ev.xcreatewindow.window);
    DestroyNotify:
      Wins.Remove(Ev.xdestroywindow.window, True);
    ReparentNotify:
      if Ev.xreparent.parent = Root then Wins.Add(Ev.xreparent.window)
      else Wins.Remove(Ev.xreparent.window, False);
    MapNotify:
      begin
        Wins.MapWin(Ev.xmap.window);
        FocusStale := True;
      end;
    UnmapNotify:
      Wins.UnmapWin(Ev.xunmap.window);
    ConfigureNotify:
      begin
        Id := Ev.xconfigure.window;
        if Ev.xconfigure.send_event <> 0 then Exit;
        if Id = Root then
        begin
          Width := Ev.xconfigure.width;
          Height := Ev.xconfigure.height;
          Render.Resize(Width, Height);
        end
        else Wins.Configure(Ev.xconfigure);
      end;
    CirculateNotify:
      Wins.Circulate(Ev.xcirculate.window, Ev.xcirculate.place = PlaceOnTop);
    PropertyNotify:
      begin
        if Ev.xproperty.window <> Root then Exit;
        if (Ev.xproperty.atom = ActiveAtom) or (Ev.xproperty.atom = ClientsAtom) then
        begin
          { the window manager may have just finished setting a client up }
          FocusStale := True;
          Wins.KindsStale;
        end
        else if Render.IsWallpaperProperty(Ev.xproperty.atom) then Render.LoadWallpaper
        else Exit;
      end;
    SelectionClear:
      begin
        Log('lost the compositor selection');
        Quit := True;
      end;
    else
      Exit;
  end;
  Dirty := True;
end;

{ True if the topmost visible window is opaque and covers the whole screen.
  With several monitors "the screen" is all of them together. }
function TApp.TopIsFullscreen: Boolean;
var
  I: Integer;
  W: TWin;
begin
  for I := Wins.Count - 1 downto 0 do
  begin
    W := Wins.At(I);
    if W.InputOnly or not W.Mapped then Continue;
    if (W.X >= Width) or (W.Y >= Height) or (W.X + W.OuterW <= 0) or (W.Y + W.OuterH <= 0) then Continue;
    if W.ShapeStale then Wins.RefreshShape(W);
    Exit((W.Depth <> 32) and (W.Opacity >= 1) and not W.Shaped and (W.X <= 0) and (W.Y <= 0)
      and (W.X + W.OuterW >= Width) and (W.Y + W.OuterH >= Height));
  end;
  Result := False;
end;

procedure TApp.UpdateBypass;
var
  I: Integer;
begin
  if not TopIsFullscreen then
  begin
    FullSince := 0;
    if Redirected then Exit;
    XCompositeRedirectSubwindows(Dpy, Root, CompositeRedirectManual);
    Render.Show;
    for I := 0 to Wins.Count - 1 do Wins.At(I).PixStale := True;
    Redirected := True;
    Dirty := True;
    Debug('redirected');
    Exit;
  end;
  if not Redirected then Exit;
  if FullSince = 0 then FullSince := GetTickCount64
  else if GetTickCount64 - FullSince >= BypassDelay then
  begin
    { the old pixmaps die with the redirection }
    for I := 0 to Wins.Count - 1 do
    begin
      Render.Forget(Wins.At(I));
      Wins.At(I).PixStale := True;
    end;
    Render.Hide;
    XCompositeUnredirectSubwindows(Dpy, Root, CompositeRedirectManual);
    Redirected := False;
    Debug('unredirected for a fullscreen window');
  end;
end;

procedure TApp.Run;
var
  Ev: TXEvent;
  Fds: TFDSet;
  Fd, MaxFd: cint;
  Wait: Integer;
begin
  Fd := ConnectionNumber(Dpy);
  while not Quit do
  begin
    FpAlarm(WatchdogSeconds);
    while XPending(Dpy) > 0 do
    begin
      XNextEvent(Dpy, @Ev);
      Handle(Ev);
    end;
    if Quit then Break;
    Server.Service;
    UpdateOpacity;
    UpdateBypass;
    if Dirty and Redirected then
    begin
      Dirty := False;
      Render.Paint(Wins);    { blocks for vsync, which paces the loop }
      Continue;
    end;
    if XPending(Dpy) > 0 then Continue;
    if Redirected and (FullSince <> 0) then Wait := 50 else Wait := 1000;
    fpFD_ZERO(Fds);
    fpFD_SET(Fd, Fds);
    MaxFd := Fd;
    Server.AddFds(Fds, MaxFd);
    FpSelect(MaxFd + 1, @Fds, nil, nil, Wait);
  end;
  FpAlarm(0);
end;

procedure TApp.Stop;
var
  I: Integer;
begin
  Server.Free;
  for I := 0 to Wins.Count - 1 do Render.Forget(Wins.At(I));
  Render.Free;
  XCloseDisplay(Dpy);    { releases the redirection and the selection }
end;

function SendMessage: Integer;
var
  I: Integer;
  Line, Reply: string;
begin
  Line := '';
  for I := 2 to ParamCount do Line := Line + ParamStr(I) + ' ';
  if not Request(SocketPath, Trim(Line), Reply) then Die('no tiecomp is answering on ' + SocketPath);
  Write(Reply);
  if Pos('err ', Reply) = 1 then Result := 1 else Result := 0;
end;

var
  App: TApp;
begin
  if (ParamCount >= 2) and (ParamStr(1) = '--msg') then Halt(SendMessage);
  if (ParamCount = 1) and (ParamStr(1) = '--version') then
  begin
    WriteLn('tiecomp ', Version);
    Halt(0);
  end;
  if ParamCount > 0 then Die('usage: tiecomp [--version | --msg COMMAND...]');
  { Mesa raises FPU exceptions that FPC leaves enabled }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  FpSignal(SIGINT, @OnSignal);
  FpSignal(SIGTERM, @OnSignal);
  App := TApp.Create;
  App.Start;
  App.Run;
  App.Stop;
  App.Free;
end.
