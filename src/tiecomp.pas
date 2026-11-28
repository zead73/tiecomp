program tiecomp;

{ tiecomp: an X11 compositor. Phase 1: draws the screen as the X server
  would, with ARGB and shaped windows, vsync and fullscreen bypass. }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, Math, BaseUnix, x, xlib, tcxext, tcwins, tcrender, tclog;

const
  Version = '0.1.0';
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
  Dirty := True;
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
      Wins.MapWin(Ev.xmap.window);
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
      if (Ev.xproperty.window = Root) and Render.IsWallpaperProperty(Ev.xproperty.atom) then Render.LoadWallpaper
      else Exit;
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
    Exit((W.Depth <> 32) and not W.Shaped and (W.X <= 0) and (W.Y <= 0)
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
  Fd: cint;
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
    FpSelect(Fd + 1, @Fds, nil, nil, Wait);
  end;
  FpAlarm(0);
end;

procedure TApp.Stop;
var
  I: Integer;
begin
  for I := 0 to Wins.Count - 1 do Render.Forget(Wins.At(I));
  Render.Free;
  XCloseDisplay(Dpy);    { releases the redirection and the selection }
end;

var
  App: TApp;
begin
  if (ParamCount = 1) and (ParamStr(1) = '--version') then
  begin
    WriteLn('tiecomp ', Version);
    Halt(0);
  end;
  if ParamCount > 0 then Die('usage: tiecomp [--version]');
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
