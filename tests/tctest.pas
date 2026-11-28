program tctest;

{ Scriptable test window. Prints its id, then obeys one command per line on
  stdin and logs button presses as "click X Y".

    tctest X Y W H RRGGBB [--alpha NN] [--override] [--shape N]

  --alpha NN  32-bit visual, hex alpha, colour premultiplied
  --shape N   cut an N x N square out of the top left corner
  --border N  N pixel white X border (outside W x H)
  --class N   set WM_CLASS (both parts) to N
  --opacity P set _NET_WM_WINDOW_OPACITY to P percent before mapping
  --managed   set WM_STATE, as a window manager would on a client
  --types A,B set _NET_WM_WINDOW_TYPE to these full atom names, in order
  --transient set WM_TRANSIENT_FOR to the root
  --type T    set _NET_WM_WINDOW_TYPE (dock, desktop, menu, tooltip, ...)
  commands: move X Y | resize W H | raise | lower | map | unmap |
            color RRGGBB | click X Y (XTest, screen position) |
            activate (names this window in _NET_ACTIVE_WINDOW) | deactivate |
            key KEYSYM (XTest) |
            hint 1|0 GX GY (send tiewm's move hint for this window) |
            opacity PERCENT (-1 removes it) | checker (patterned wallpaper) |
            iconify | desktop N | present (the last three ask the window manager;
            present is a _NET_ACTIVE_WINDOW request) |
            wallpaper RRGGBB (sets the root pixmap and _XROOTPMAP_ID) | quit }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, Classes, BaseUnix, x, xlib, xutil, xatom;

function XShapeCombineRectangles(dpy: PDisplay; w: TWindow; kind, xo, yo: cint; r: PXRectangle;
  n, op, ordering: cint): cint; cdecl; external 'Xext';
function XTestFakeMotionEvent(dpy: PDisplay; screen, x, y: cint; delay: culong): cint; cdecl; external 'Xtst';
function XTestFakeKeyEvent(dpy: PDisplay; keycode: cuint; press: TBool; delay: culong): cint; cdecl;
  external 'Xtst';
function XTestFakeButtonEvent(dpy: PDisplay; button: cuint; press: TBool; delay: culong): cint; cdecl;
  external 'Xtst';

var
  Dpy: PDisplay;
  Win: TWindow;
  GC: TGC;
  Alpha: Integer = -1;
  Colour: culong;

function Pixel(RGB: culong): culong;
var
  R, G, B: culong;
begin
  if Alpha < 0 then Exit(RGB);
  R := ((RGB shr 16) and $FF) * culong(Alpha) div 255;
  G := ((RGB shr 8) and $FF) * culong(Alpha) div 255;
  B := (RGB and $FF) * culong(Alpha) div 255;
  Result := (culong(Alpha) shl 24) or (R shl 16) or (G shl 8) or B;
end;

procedure Paint;
begin
  XSetForeground(Dpy, GC, Pixel(Colour));
  XFillRectangle(Dpy, Win, GC, 0, 0, 4000, 4000);
end;

procedure Wallpaper(RGB: culong);
var
  Root: TWindow;
  Pix: TPixmap;
  G: TGC;
  Prop: TAtom;
begin
  Root := DefaultRootWindow(Dpy);
  Pix := XCreatePixmap(Dpy, Root, 64, 64, DefaultDepth(Dpy, DefaultScreen(Dpy)));
  G := XCreateGC(Dpy, Pix, 0, nil);
  XSetForeground(Dpy, G, RGB);
  XFillRectangle(Dpy, Pix, G, 0, 0, 64, 64);
  XFreeGC(Dpy, G);
  Prop := XInternAtom(Dpy, '_XROOTPMAP_ID', False);
  XChangeProperty(Dpy, Root, Prop, XA_PIXMAP, 32, PropModeReplace, @Pix, 1);
end;

procedure SetActive(Active: Boolean);
var
  Prop: TAtom;
begin
  Prop := XInternAtom(Dpy, '_NET_ACTIVE_WINDOW', False);
  if Active then
    XChangeProperty(Dpy, DefaultRootWindow(Dpy), Prop, XA_WINDOW, 32, PropModeReplace, @Win, 1)
  else XDeleteProperty(Dpy, DefaultRootWindow(Dpy), Prop);
end;

procedure Ask(const Message: PChar; Target: TWindow; A, B: clong);
var
  E: TXEvent;
begin
  FillChar(E, SizeOf(E), 0);
  E.xclient._type := ClientMessage;
  E.xclient.window := Target;
  E.xclient.message_type := XInternAtom(Dpy, Message, False);
  E.xclient.format := 32;
  E.xclient.data.l[0] := A;
  E.xclient.data.l[1] := B;
  XSendEvent(Dpy, DefaultRootWindow(Dpy), False, SubstructureRedirectMask or SubstructureNotifyMask, @E);
end;

procedure Hint(Start, GX, GY: clong);
var
  E: TXEvent;
  Owner: TWindow;
begin
  Owner := XGetSelectionOwner(Dpy, XInternAtom(Dpy, '_TIECOMP_S0', False));
  if Owner = None then Exit;
  FillChar(E, SizeOf(E), 0);
  E.xclient._type := ClientMessage;
  E.xclient.window := Win;
  E.xclient.message_type := XInternAtom(Dpy, '_TIECOMP_MOVE', False);
  E.xclient.format := 32;
  E.xclient.data.l[0] := Win;
  E.xclient.data.l[1] := Start;
  E.xclient.data.l[2] := GX;
  E.xclient.data.l[3] := GY;
  XSendEvent(Dpy, Owner, False, 0, @E);
end;

{ -1 removes the property }
procedure Opacity(Percent: Integer);
var
  Prop: TAtom;
  Value: culong;
begin
  Prop := XInternAtom(Dpy, '_NET_WM_WINDOW_OPACITY', False);
  if Percent < 0 then XDeleteProperty(Dpy, Win, Prop)
  else
  begin
    Value := culong(Percent) * $FFFFFFFF div 100;
    XChangeProperty(Dpy, Win, Prop, XA_CARDINAL, 32, PropModeReplace, @Value, 1);
  end;
end;

{ a wallpaper with detail in it, so that blur shows }
procedure Checker;
var
  Root: TWindow;
  Pix: TPixmap;
  G: TGC;
  Prop: TAtom;
  I, J, W, H: Integer;
const
  Colours: array[0..3] of culong = ($E0E0E0, $2060C0, $C06020, $20A040);
begin
  Root := DefaultRootWindow(Dpy);
  { screen sized: compositors differ in whether they tile a small one }
  W := DisplayWidth(Dpy, DefaultScreen(Dpy));
  H := DisplayHeight(Dpy, DefaultScreen(Dpy));
  Pix := XCreatePixmap(Dpy, Root, W, H, DefaultDepth(Dpy, DefaultScreen(Dpy)));
  G := XCreateGC(Dpy, Pix, 0, nil);
  for I := 0 to W div 8 do
    for J := 0 to H div 8 do
    begin
      XSetForeground(Dpy, G, Colours[(I + J * 3) mod 4]);
      XFillRectangle(Dpy, Pix, G, I * 8, J * 8, 8, 8);
    end;
  XFreeGC(Dpy, G);
  Prop := XInternAtom(Dpy, '_XROOTPMAP_ID', False);
  XChangeProperty(Dpy, Root, Prop, XA_PIXMAP, 32, PropModeReplace, @Pix, 1);
end;

procedure Command(const Line: string);
var
  P: TStringList;

  function N(I: Integer): Integer;
  begin
    Result := StrToInt(P[I]);
  end;

begin
  P := TStringList.Create;
  P.Delimiter := ' ';
  P.DelimitedText := Line;
  if P.Count > 0 then
    case P[0] of
      'move': XMoveWindow(Dpy, Win, N(1), N(2));
      'resize': XResizeWindow(Dpy, Win, N(1), N(2));
      'raise': XRaiseWindow(Dpy, Win);
      'lower': XLowerWindow(Dpy, Win);
      'map': XMapWindow(Dpy, Win);
      'unmap': XUnmapWindow(Dpy, Win);
      'color': begin Colour := StrToInt('$' + P[1]); Paint; end;
      'click':
        begin
          XTestFakeMotionEvent(Dpy, -1, N(1), N(2), 0);
          XTestFakeButtonEvent(Dpy, 1, 1, 0);
          XTestFakeButtonEvent(Dpy, 1, 0, 0);
        end;
      'activate': SetActive(True);
      'deactivate': SetActive(False);
      'wallpaper': Wallpaper(StrToInt('$' + P[1]));
      'key':
        begin
          XTestFakeKeyEvent(Dpy, XKeysymToKeycode(Dpy, XStringToKeysym(PChar(P[1]))), 1, 0);
          XTestFakeKeyEvent(Dpy, XKeysymToKeycode(Dpy, XStringToKeysym(PChar(P[1]))), 0, 0);
        end;
      'hint': Hint(N(1), N(2), N(3));
      'opacity': Opacity(N(1));
      'checker': Checker;
      'iconify': XIconifyWindow(Dpy, Win, DefaultScreen(Dpy));
      'desktop': Ask('_NET_CURRENT_DESKTOP', DefaultRootWindow(Dpy), N(1), 0);
      'present': Ask('_NET_ACTIVE_WINDOW', Win, 2, 0);
      'quit': Halt(0);
    end;
  P.Free;
  XFlush(Dpy);
end;

var
  X0, Y0, W, H, I, Cut: Integer;
  Border: Integer = 0;
  Managed: Boolean = False;
  ClassName: AnsiString = '';
  ClassText: AnsiString;
  Percent: Integer = -1;
  WinType: string = '';
  Types: string = '';
  Transient: Boolean = False;
  List: TStringList;
  Atoms: array[0..7] of TAtom;
  TypeAtom: TAtom;
  State: array[0..1] of culong = (1, 0);
  Override: Boolean = False;
  Vi: TXVisualInfo;
  Swa: TXSetWindowAttributes;
  Mask: culong;
  Rects: array[0..1] of TXRectangle;
  Hints: TXSizeHints;
  Ev: TXEvent;
  Fds: TFDSet;
  Buf: array[0..511] of Char;
  Pending: string = '';
  Got, At: Integer;
begin
  X0 := StrToInt(ParamStr(1)); Y0 := StrToInt(ParamStr(2));
  W := StrToInt(ParamStr(3)); H := StrToInt(ParamStr(4));
  Colour := StrToInt('$' + ParamStr(5));
  Cut := 0;
  I := 6;
  while I <= ParamCount do
  begin
    case ParamStr(I) of
      '--alpha': begin Alpha := StrToInt('$' + ParamStr(I + 1)); Inc(I); end;
      '--shape': begin Cut := StrToInt(ParamStr(I + 1)); Inc(I); end;
      '--override': Override := True;
      '--opacity': begin Percent := StrToInt(ParamStr(I + 1)); Inc(I); end;
      '--class': begin ClassName := ParamStr(I + 1); Inc(I); end;
      '--managed': Managed := True;
      '--transient': Transient := True;
      '--types': begin Types := ParamStr(I + 1); Inc(I); end;
      '--type': begin WinType := UpperCase(ParamStr(I + 1)); Inc(I); end;
      '--border': begin Border := StrToInt(ParamStr(I + 1)); Inc(I); end;
    end;
    Inc(I);
  end;
  Dpy := XOpenDisplay(nil);
  if Dpy = nil then Halt(1);
  FillChar(Swa, SizeOf(Swa), 0);
  Swa.override_redirect := Ord(Override);
  Swa.event_mask := ExposureMask or ButtonPressMask;
  Mask := CWOverrideRedirect or CWEventMask or CWBackPixel or CWBorderPixel;
  if Alpha >= 0 then
  begin
    if XMatchVisualInfo(Dpy, DefaultScreen(Dpy), 32, TrueColor, @Vi) = 0 then Halt(1);
    Swa.colormap := XCreateColormap(Dpy, DefaultRootWindow(Dpy), Vi.visual, AllocNone);
    Win := XCreateWindow(Dpy, DefaultRootWindow(Dpy), X0, Y0, W, H, 0, 32, InputOutput, Vi.visual,
      Mask or CWColormap, @Swa);
  end
  else
    Win := XCreateWindow(Dpy, DefaultRootWindow(Dpy), X0, Y0, W, H, 0, CopyFromParent, InputOutput, nil,
      Mask, @Swa);
  FillChar(Hints, SizeOf(Hints), 0);
  Hints.flags := USPosition or USSize;
  XSetWMNormalHints(Dpy, Win, @Hints);
  XStoreName(Dpy, Win, 'tctest');
  if Cut > 0 then
  begin
    Rects[0].x := Cut; Rects[0].y := 0; Rects[0].width := W - Cut; Rects[0].height := Cut;
    Rects[1].x := 0; Rects[1].y := Cut; Rects[1].width := W; Rects[1].height := H - Cut;
    XShapeCombineRectangles(Dpy, Win, 0, 0, 0, @Rects[0], 2, 0, 0);
  end;
  if Border > 0 then
  begin
    XSetWindowBorder(Dpy, Win, $FFFFFF);
    XSetWindowBorderWidth(Dpy, Win, Border);
  end;
  if Managed then
  begin
    TypeAtom := XInternAtom(Dpy, 'WM_STATE', False);
    XChangeProperty(Dpy, Win, TypeAtom, TypeAtom, 32, PropModeReplace, @State, 2);
  end;
  if WinType <> '' then
  begin
    TypeAtom := XInternAtom(Dpy, PChar('_NET_WM_WINDOW_TYPE_' + WinType), False);
    XChangeProperty(Dpy, Win, XInternAtom(Dpy, '_NET_WM_WINDOW_TYPE', False), XA_ATOM, 32,
      PropModeReplace, @TypeAtom, 1);
  end;
  if Types <> '' then
  begin
    List := TStringList.Create;
    List.CommaText := Types;
    for I := 0 to List.Count - 1 do Atoms[I] := XInternAtom(Dpy, PChar(List[I]), False);
    XChangeProperty(Dpy, Win, XInternAtom(Dpy, '_NET_WM_WINDOW_TYPE', False), XA_ATOM, 32,
      PropModeReplace, @Atoms[0], List.Count);
    List.Free;
  end;
  if Transient then XSetTransientForHint(Dpy, Win, DefaultRootWindow(Dpy));
  if Percent >= 0 then Opacity(Percent);
  if ClassName <> '' then
  begin
    ClassText := ClassName + #0 + ClassName + #0;
    XChangeProperty(Dpy, Win, XInternAtom(Dpy, 'WM_CLASS', False), XA_STRING, 8, PropModeReplace,
      PByte(PAnsiChar(ClassText)), Length(ClassText));
  end;
  GC := XCreateGC(Dpy, Win, 0, nil);
  XMapWindow(Dpy, Win);
  XFlush(Dpy);
  WriteLn('0x', HexStr(Win, 8));
  Flush(Output);
  while True do
  begin
    while XPending(Dpy) > 0 do
    begin
      XNextEvent(Dpy, @Ev);
      if Ev._type = Expose then Paint
      else if Ev._type = ButtonPress then
      begin
        WriteLn('click ', Ev.xbutton.x_root, ' ', Ev.xbutton.y_root);
        Flush(Output);
      end;
    end;
    XFlush(Dpy);
    fpFD_ZERO(Fds);
    fpFD_SET(0, Fds);
    fpFD_SET(ConnectionNumber(Dpy), Fds);
    if FpSelect(ConnectionNumber(Dpy) + 1, @Fds, nil, nil, 100) <= 0 then Continue;
    if fpFD_ISSET(0, Fds) = 0 then Continue;
    Got := FpRead(0, Buf, SizeOf(Buf));
    if Got <= 0 then Halt(0);
    for At := 0 to Got - 1 do
      if Buf[At] = #10 then
      begin
        Command(Pending);
        Pending := '';
      end
      else Pending := Pending + Buf[At];
  end;
end.
