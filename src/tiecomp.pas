program tiecomp;

{ tiecomp: an X11 compositor. Draws the screen with ARGB and shaped windows,
  vsync, fullscreen bypass, focus opacity, fades, window animations, wobbly
  windows, shadows, rounded corners, blur and a desktop cube, adjusted live
  over a socket.

    tiecomp                    run as the compositor
    tiecomp --msg COMMAND...   send one command to the running one
    tiecomp --version }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, Math, BaseUnix, x, xlib, xatom, tcxext, tcwins, tcrender, tclog,
  tcconf, tcsock, tcanim, tcwobble, tcrules;

const
  Version = '0.6.0';
  BypassDelay = 300;       { ms a window must stay fullscreen before unredirecting }
  WatchdogSeconds = 5;     { SIGALRM kills a hung compositor, freeing the screen }
  PictureSeconds = 30;     { reading a very large picture is not being hung }
  UnmapGrace = 20;         { ms given the window manager to say why it unmapped }
  HoldLimit = 200;         { ms a frame may stay without its client before it is redrawn }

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
    ActiveAtom, ClientsAtom, MoveAtom, OpacityAtom: TAtom;
    CurDeskAtom, NumDeskAtom, WinDeskAtom, KeepAtom, CubeAtom: TAtom;
    CurDesk, NumDesk: Integer;
    KeepWm: TWindow;       { the window manager's check window while it keeps
                             other workspaces mapped, else None }
    CubeOn: Boolean;
    CubeFrom, CubeSteps, CubeFrames: Integer;
    CubeStart: QWord;
    CubeAdvertised: Boolean;
    ActiveTop: TWindow;    { root child holding the focused window }
    FocusStale: Boolean;
    Animating: Boolean;    { something is moving: keep painting }
    Waiting: Boolean;      { an unmap is not yet classified }
    Frozen: Double;        { debugging: hold animations at this progress, or -1 }
    function CubeAt: Double;
    function OnCommand(const Line: string): string;
    procedure UseBackdrop;
    function RootValue(Atom: TAtom; Default: Integer): Integer;
    procedure ReadKeep;
    procedure Advertise(Want: Boolean);
    function Shown: Integer;
    function Elsewhere(W: TWin): Boolean;
    procedure SwitchedDesktop;
    procedure MoveHint(var Ev: TXClientMessageEvent);
    procedure Configured(var Ev: TXConfigureEvent);
    procedure RunWobble(W: TWin; Millis: Double);
    procedure UpdateOpacity;
    procedure MapWindow(Id: TWindow);
    procedure Classify(W: TWin);
    procedure Animate;
    procedure Finish(W: TWin);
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
  Value, Previous, Why: string;
  I: Integer;
begin
  { "freeze P" holds every animation at progress P, so tests can look at it;
    not a setting, and only there when debugging }
  if (GetEnvironmentVariable('TIECOMP_DEBUG') <> '') and (Copy(Line, 1, 7) = 'freeze ') then
  begin
    Value := Trim(Copy(Line, 8, MaxInt));
    if Value = 'off' then Frozen := -1
    else Frozen := EnsureRange(StrToIntDef(Value, 0), 0, 100) / 100;
    Dirty := True;
    Exit('ok'#10);
  end;
  { "step MS" runs the wobble springs that far while frozen }
  if (GetEnvironmentVariable('TIECOMP_DEBUG') <> '') and (Copy(Line, 1, 5) = 'step ') then
  begin
    for I := 0 to Wins.Count - 1 do RunWobble(Wins.At(I), StrToIntDef(Trim(Copy(Line, 6, MaxInt)), 0));
    Dirty := True;
    Exit('ok'#10);
  end;
  Previous := Paths[piCubeImage];
  Result := Command(Line, Changed);
  if Changed and (Trim(Line) <> 'reload') and (Paths[piCubeImage] <> Previous) then
  begin
    { just chosen: if it cannot be shown, say so and keep the old one }
    FpAlarm(PictureSeconds);
    Why := Render.SetBackdrop(Paths[piCubeImage]);
    if Why <> '' then
    begin
      Paths[piCubeImage] := Previous;
      Changed := False;
      Result := 'err ' + StringReplace(Why, #10, ' ', [rfReplaceAll]) + #10;
    end;
  end;
  if Trim(Line) = 'reload' then
  begin
    UseBackdrop;
    LoadRules;
    Wins.KindsStale;
    FocusStale := True;
  end;
  if Changed then
  begin
    Dirty := True;
    if (Values[siCubeTime] > 0) <> CubeAdvertised then Advertise(Values[siCubeTime] > 0);
  end;
end;

{ The picture named in the config file. A bad one is reported and left named,
  so that "save" does not drop it }
procedure TApp.UseBackdrop;
var
  Why: string;
begin
  FpAlarm(PictureSeconds);    { the main loop sets the watchdog back }
  Why := Render.SetBackdrop(Paths[piCubeImage]);
  if Why = '' then Exit;
  Log(Why);
  Render.SetBackdrop('');
end;

function TApp.RootValue(Atom: TAtom; Default: Integer): Integer;
var
  AType: TAtom;
  AFormat: cint;
  N, After: culong;
  Data: PByte;
begin
  Result := Default;
  Data := nil;
  if (XGetWindowProperty(Dpy, Root, Atom, 0, 1, False, AnyPropertyType, @AType, @AFormat, @N, @After,
      @Data) = Success) and (Data <> nil) then
  begin
    if (AFormat = 32) and (N >= 1) then Result := PCULong(Data)^ and $FFFFFFFF;
    XFree(Data);
  end;
end;

{ tiewm names its check window; a stale property left by a crash names one
  that no longer exists }
procedure TApp.ReadKeep;
var
  A: TXWindowAttributes;
begin
  KeepWm := RootValue(KeepAtom, 0);
  if (KeepWm <> None) and (XGetWindowAttributes(Dpy, KeepWm, @A) = 0) then KeepWm := None;
  Dirty := True;
end;

{ Asks the window manager to keep other workspaces mapped (for the cube), or
  to stop. Sent only once we are ready to leave them out of the screen. }
procedure TApp.Advertise(Want: Boolean);
var
  Value: culong;
  E: TXEvent;
begin
  CubeAdvertised := Want;
  Value := Ord(Want);
  XChangeProperty(Dpy, Owner, CubeAtom, XA_CARDINAL, 32, PropModeReplace, @Value, 1);
  FillChar(E, SizeOf(E), 0);
  E.xclient._type := ClientMessage;
  E.xclient.window := Root;
  E.xclient.message_type := CubeAtom;
  E.xclient.format := 32;
  E.xclient.data.l[0] := Owner;
  XSendEvent(Dpy, Root, False, SubstructureRedirectMask or SubstructureNotifyMask, @E);
  XFlush(Dpy);
end;

{ The workspace to draw, or -1 when there is nothing to leave out }
function TApp.Shown: Integer;
begin
  if KeepWm = None then Result := -1 else Result := CurDesk;
end;

function TApp.Elsewhere(W: TWin): Boolean;
begin
  Result := (KeepWm <> None) and W.Mapped and (W.Desktop >= 0) and (W.Desktop <> CurDesk);
end;

procedure TApp.SwitchedDesktop;
var
  Old, Steps: Integer;
begin
  Old := CurDesk;
  NumDesk := Max(1, RootValue(NumDeskAtom, 1));
  CurDesk := RootValue(CurDeskAtom, 0);
  if CurDesk = Old then Exit;
  Dirty := True;
  if (KeepWm = None) or (Values[siCubeTime] <= 0) or not Redirected or (NumDesk < 2)
    or (Old >= NumDesk) or (CurDesk >= NumDesk) then
  begin
    CubeOn := False;
    Exit;
  end;
  { the short way round }
  Steps := ((CurDesk - Old) mod NumDesk + NumDesk) mod NumDesk;
  if Steps > NumDesk div 2 then Steps := Steps - NumDesk;
  CubeFrom := Old;
  CubeSteps := Steps;
  CubeStart := GetTickCount64;
  CubeFrames := 0;
  CubeOn := True;
end;

{ tiewm telling us a drag started or ended (see _TIECOMP_S<screen>) }
procedure TApp.MoveHint(var Ev: TXClientMessageEvent);
var
  W: TWin;
begin
  W := Wins.Find(Ev.data.l[0]);
  if (W = nil) or W.InputOnly then Exit;
  Debug(Format('move hint 0x%x start %d grab %d,%d', [W.Id, Ev.data.l[1], Ev.data.l[2], Ev.data.l[3]]));
  if Ev.data.l[1] = 0 then WobbleRelease(W.Wobble)
  else if (Values[siWobble] > 0) and W.Mapped then
    WobbleGrab(W.Wobble, Ev.data.l[2] / Max(1, W.OuterW), Ev.data.l[3] / Max(1, W.OuterH));
end;

{ A held window that moves leaves its free points behind }
procedure TApp.Configured(var Ev: TXConfigureEvent);
var
  W: TWin;
  OldX, OldY: Integer;
begin
  W := Wins.Find(Ev.window);
  if W = nil then Exit;
  OldX := W.X;
  OldY := W.Y;
  Wins.Configure(Ev);
  if W.Wobble.Held and W.Mapped and Redirected and ((W.X <> OldX) or (W.Y <> OldY)) then
    WobbleMove(W.Wobble, (W.X - OldX) * Values[siWobble], (W.Y - OldY) * Values[siWobble], GetTickCount64);
end;

procedure TApp.RunWobble(W: TWin; Millis: Double);
begin
  if WobbleRun(W.Wobble, Millis, Values[siStiffness], Values[siFriction]) and not W.Wobble.Held then
    Debug(Format('wobble settled after %d ms', [W.Wobble.Age]));
end;

function TimeOf(Kind: TAnimKind): Double;
begin
  case Kind of
    akOpen: Result := Values[siOpenTime];
    akClose: Result := Values[siCloseTime];
    akShow: Result := Values[siShowTime];
    akHide: Result := Values[siHideTime];
  else Result := 0;
  end;
end;

procedure StartEffect(W: TWin; Kind: TAnimKind);
var
  Scale: Double;
begin
  if Kind = akOpen then Scale := Values[siOpenScale] else Scale := Values[siCloseScale];
  StartAnim(W.Anim, Kind, W.Cur, W.Anim.Kind = akNone, GetTickCount64, TimeOf(Kind), Scale, W.OuterH);
  W.Cur := AnimAt(W.Anim, 0);
end;

procedure TApp.MapWindow(Id: TWindow);
var
  W: TWin;
  Kind: TAnimKind;
begin
  W := Wins.Find(Id);
  if (W = nil) or W.InputOnly then Exit;
  if W.Hidden then Kind := akShow else Kind := akOpen;
  { an unmap and map in one go is a window being rearranged, not shown }
  if (W.UnmappedAt <> 0) and (W.Anim.Kind = akNone) then Kind := akNone;
  Wins.MapWin(Id);
  W.Hidden := False;
  if (Kind <> akNone) and (TimeOf(Kind) > 0) and Redirected then StartEffect(W, Kind)
  else
  begin
    W.Anim.Kind := akNone;
    W.Cur := Rest;
  end;
end;

{ A window was unmapped a moment ago: closing it, or only hiding it? }
procedure TApp.Classify(W: TWin);
var
  Kind: TAnimKind;
begin
  W.UnmappedAt := 0;
  if not W.Gone and Wins.IsManaged(W) then Kind := akHide else Kind := akClose;
  W.Hidden := Kind = akHide;
  Debug(Format('0x%x unmapped: %s (copy %d, gone %d)', [W.Id, AnimNames[Kind], Ord(W.Copy <> 0), Ord(W.Gone)]));
  if (TimeOf(Kind) > 0) and (W.Copy <> 0) and Redirected then StartEffect(W, Kind)
  else Finish(W);
  Dirty := True;
end;

{ An animation is over, or never ran: an unmapped window leaves the screen }
procedure TApp.Finish(W: TWin);
begin
  W.Anim.Kind := akNone;
  W.Cur := Rest;
  if W.Gone then Wins.Discard(W)
  else if not W.Mapped then
  begin
    Render.Forget(W);
    W.PixStale := True;
  end;
end;

function TApp.CubeAt: Double;
begin
  if Frozen >= 0 then Result := Frozen
  else if Values[siCubeTime] <= 0 then Result := 1
  else Result := Min(1, (GetTickCount64 - CubeStart) / (Values[siCubeTime] * 1000));
end;

{ Advances every animation and fade to now }
procedure TApp.Animate;
var
  I: Integer;
  W: TWin;
  Now: QWord;
  P: Double;
begin
  Now := GetTickCount64;
  Animating := False;
  Waiting := False;
  if CubeOn then
  begin
    if CubeAt >= 1 then
    begin
      Debug(Format('cube: %d frames in %d ms', [CubeFrames, GetTickCount64 - CubeStart]));
      CubeOn := False;
      Render.DropFaces;
      Dirty := True;
    end
    else if Frozen < 0 then
    begin
      Animating := True;
      Dirty := True;
    end;
  end;
  for I := Wins.Count - 1 downto 0 do
  begin
    W := Wins.At(I);
    if W.UnmappedAt <> 0 then
    begin
      if W.Gone or (Now - W.UnmappedAt >= UnmapGrace) then
      begin
        Classify(W);
        { the window may be gone from the list now }
        if (I >= Wins.Count) or (Wins.At(I) <> W) then Continue;
      end
      else Waiting := True;
    end
    else if W.Gone and (W.Anim.Kind <> akClose) then
    begin
      Classify(W);
      Continue;
    end;

    if (W.HeldAt <> 0) and W.Mapped then
    begin
      if Now - W.HeldAt >= HoldLimit then
      begin
        { the frame is staying: show what it looks like now }
        W.HeldAt := 0;
        W.TexStale := True;
        Dirty := True;
      end
      else Waiting := True;
    end;

    if W.Fading then
    begin
      if Frozen >= 0 then P := Frozen
      else if W.FadeLength <= 0 then P := 1
      else P := Min(1, (Now - W.FadeStart) / W.FadeLength);
      W.Faded := W.FadeFrom + (W.Target - W.FadeFrom) * P;
      W.Fading := P < 1;
      if Frozen < 0 then
      begin
        Animating := Animating or W.Fading;
        Dirty := True;
      end;
    end;

    if W.Anim.Kind <> akNone then
    begin
      if Frozen >= 0 then P := Frozen else P := AnimProgress(W.Anim, Now);
      W.Cur := AnimAt(W.Anim, P);
      if Frozen < 0 then Dirty := True;
      if P >= 1 then
      begin
        Debug(Format('animation %s: %d frames in %d ms', [AnimNames[W.Anim.Kind], W.Anim.Frames, Now - W.Anim.Start]));
        Dirty := True;
        { a ghost is freed by this; anything else is at rest and drawn on }
        if W.Gone then
        begin
          Finish(W);
          Continue;
        end;
        Finish(W);
      end
      else Animating := Animating or (Frozen < 0);
    end;
    W.Opacity := W.Faded * W.Cur.Alpha;

    if W.Wobble.Active and (Frozen < 0) then
    begin
      { a stall must not turn into one huge leap }
      RunWobble(W, Min(100, Now - W.Wobble.Last));
      W.Wobble.Last := Now;
      Animating := Animating or W.Wobble.Active;
      Dirty := True;
    end;
  end;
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
  Wanted: Double;
begin
  Render.KeepCopies := (Values[siCloseTime] > 0) or (Values[siHideTime] > 0);
  Render.Style.Corner := Values[siCorner];
  Render.Style.ShadowRadius := Values[siShadowRadius];
  Render.Style.ShadowOpacity := Values[siShadowOpacity];
  Render.Style.ShadowX := Values[siShadowX];
  Render.Style.ShadowY := Values[siShadowY];
  Render.Style.Dim := Values[siDim];
  Render.Style.Blur := Round(Values[siBlur]);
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
    { a window's own opacity replaces the focus settings: tray icon holders
      and the like make themselves invisible this way }
    if W.OwnOpacity >= 0 then Wanted := W.OwnOpacity
    else if W.Style.Opacity >= 0 then Wanted := W.Style.Opacity
    else if not W.Fades then Wanted := 1
    else if W.Id = ActiveTop then Wanted := Values[siActiveOpacity]
    else Wanted := Values[siInactiveOpacity];
    W.Dimmed := W.Fades and (W.Id <> ActiveTop);
    if not W.Seen then
    begin
      { a newly mapped window starts where it belongs: opening animates it }
      W.Seen := True;
      W.Target := Wanted;
      W.Faded := Wanted;
      W.Fading := False;
    end
    else if Wanted <> W.Target then
    begin
      W.FadeFrom := W.Faded;
      W.Target := Wanted;
      W.FadeStart := GetTickCount64;
      { picom fades at a fixed rate, so a small step takes less time }
      W.FadeLength := Values[siFadeTime] * 1000 * Abs(Wanted - W.FadeFrom);
      W.Fading := True;
      Dirty := True;
    end;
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

  { a second selection of our own: tiewm sends move hints to its owner }
  XSetSelectionOwner(Dpy, XInternAtom(Dpy, PChar('_TIECOMP_S' + IntToStr(Scr)), False), Owner, CurrentTime);
  MoveAtom := XInternAtom(Dpy, '_TIECOMP_MOVE', False);
  OpacityAtom := XInternAtom(Dpy, '_NET_WM_WINDOW_OPACITY', False);
  CurDeskAtom := XInternAtom(Dpy, '_NET_CURRENT_DESKTOP', False);
  NumDeskAtom := XInternAtom(Dpy, '_NET_NUMBER_OF_DESKTOPS', False);
  WinDeskAtom := XInternAtom(Dpy, '_NET_WM_DESKTOP', False);
  KeepAtom := XInternAtom(Dpy, '_TIEWM_KEEPS_MAPPED', False);
  CubeAtom := XInternAtom(Dpy, '_TIECOMP_CUBE', False);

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
  Frozen := -1;
  LoadConfig;
  UseBackdrop;
  LoadRules;
  { only now that this display is ours may a leftover socket be replaced }
  Server := TServer.Create(SocketPath, @OnCommand);
  if not Server.Listening then Log('no control socket (is XDG_RUNTIME_DIR set?)');
  NumDesk := Max(1, RootValue(NumDeskAtom, 1));
  CurDesk := RootValue(CurDeskAtom, 0);
  ReadKeep;
  { redirected and watching: now other workspaces may be left mapped }
  Advertise(Values[siCubeTime] > 0);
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
      if W.Mapped and (CubeOn or not Elsewhere(W)) then Dirty := True;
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
      begin
        if (KeepWm <> None) and (Ev.xdestroywindow.window = KeepWm) then KeepWm := None;
        Wins.Remove(Ev.xdestroywindow.window, True);
      end;
    ReparentNotify:
      if Ev.xreparent.parent = Root then Wins.Add(Ev.xreparent.window)
      else Wins.Remove(Ev.xreparent.window, False);
    MapNotify:
      begin
        Wins.ClientMapped(Ev.xmap.window, True);
        MapWindow(Ev.xmap.window);
        FocusStale := True;
      end;
    UnmapNotify:
      begin
        Wins.ClientMapped(Ev.xunmap.window, False);
        Wins.UnmapWin(Ev.xunmap.window);
      end;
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
        else Configured(Ev.xconfigure);
      end;
    CirculateNotify:
      Wins.Circulate(Ev.xcirculate.window, Ev.xcirculate.place = PlaceOnTop);
    PropertyNotify:
      begin
        if Ev.xproperty.window <> Root then
        begin
          if Ev.xproperty.atom = OpacityAtom then W := Wins.Find(Ev.xproperty.window)
          else if Ev.xproperty.atom = WinDeskAtom then
          begin
            W := Wins.ByClient(Ev.xproperty.window);
            if W = nil then W := Wins.Find(Ev.xproperty.window);
          end
          else Exit;
          if W = nil then Exit;
          W.KindStale := True;
        end
        else if Ev.xproperty.atom = CurDeskAtom then SwitchedDesktop
        else if Ev.xproperty.atom = KeepAtom then ReadKeep
        else
        if (Ev.xproperty.atom = ActiveAtom) or (Ev.xproperty.atom = ClientsAtom) then
        begin
          { the window manager may have just finished setting a client up }
          FocusStale := True;
          Wins.KindsStale;
        end
        else if Render.IsWallpaperProperty(Ev.xproperty.atom) then Render.LoadWallpaper
        else Exit;
      end;
    ClientMessage:
      if (Ev.xclient.message_type = MoveAtom) and (Ev.xclient.format = 32) then MoveHint(Ev.xclient)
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
    if W.InputOnly or not W.Visible then Continue;
    if (W.X >= Width) or (W.Y >= Height) or (W.X + W.OuterW <= 0) or (W.Y + W.OuterH <= 0) then Continue;
    { another workspace's window above everything of ours: the server would
      show it the moment we stopped redirecting }
    if Elsewhere(W) then Exit(False);
    if not W.Mapped or (W.Anim.Kind <> akNone) or W.Wobble.Active then Exit(False);
    if W.ShapeStale then Wins.RefreshShape(W);
    Exit((W.Depth <> 32) and (W.Opacity >= 1) and not (W.Dimmed and (Values[siDim] > 0)) and not W.Shaped and (W.X <= 0) and (W.Y <= 0)
      and (W.X + W.OuterW >= Width) and (W.Y + W.OuterH >= Height));
  end;
  Result := False;
end;

procedure TApp.UpdateBypass;
var
  I: Integer;
begin
  if CubeOn or not TopIsFullscreen then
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
    { the old pixmaps die with the redirection, and ghosts with them }
    for I := Wins.Count - 1 downto 0 do
    begin
      if Wins.At(I).Gone then
      begin
        Wins.Discard(Wins.At(I));
        Continue;
      end;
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
  Painted: QWord;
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
    Animate;
    UpdateBypass;
    if Dirty and Redirected then
    begin
      Dirty := False;
      Painted := GetTickCount64;
      { either call blocks for vsync, which paces the loop }
      if CubeOn then
      begin
        Render.PaintCube(Wins, CubeFrom, CubeSteps, NumDesk, CubeAt, Values[siCubeZoom]);
        Inc(CubeFrames);
      end
      else Render.Paint(Wins, Shown);
      { without working vsync an animation must not spin the processor }
      if Animating and (GetTickCount64 - Painted < 4) then Sleep(4);
      Continue;
    end;
    if XPending(Dpy) > 0 then Continue;
    if Waiting then Wait := UnmapGrace
    else if Animating then Wait := 4
    else if Redirected and (FullSince <> 0) then Wait := 50
    else Wait := 1000;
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
  if CubeAdvertised then
  begin
    { have the other workspaces unmapped while we still hide them }
    Advertise(False);
    XSync(Dpy, 0);
    Sleep(150);
  end;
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
  { longer than the panel's polls: choosing a picture means reading it }
  if not Request(SocketPath, Trim(Line), Reply, 15000) then Die('no tiecomp is answering on ' + SocketPath);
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
