program tcspike;

{ Phase 0 spike: redirect one window, draw its live contents on a rotating
  mesh in our own window.

    tcspike --id 0x1200003 [--angle DEG] [--shot PREFIX]

  --angle  hold the mesh at this angle instead of swinging it
  --shot   on SIGUSR1 write the next frame to PREFIX-N.ppm }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, Math, BaseUnix, x, xlib, xutil, gl, glx, tcxext;

const
  WinW = 800;
  WinH = 600;
  Grid = 16;   { mesh cells per side; wobbly will move these points }

var
  Dpy: PDisplay;
  Scr: cint;
  Target, Own: TWindow;
  Ctx: TGLXContext;
  Pix: TPixmap = 0;
  GlxPix: TXID = 0;
  Tex: GLuint;
  PixCfg: TGLXFBConfig;
  PixFormat: cint;
  YInverted: Boolean;
  TW, TH: Integer;
  DamageBase, ErrorBase: cint;
  Damage: TDamage;
  WantShot: Boolean = False;
  Quit: Boolean = False;
  XErrors: Integer = 0;

procedure Die(const Msg: string);
begin
  WriteLn(StdErr, 'tcspike: ', Msg);
  Halt(1);
end;

function OnXError(D: PDisplay; E: PXErrorEvent): cint; cdecl;
var
  Buf: array[0..127] of Char;
begin
  XGetErrorText(D, E^.error_code, @Buf[0], SizeOf(Buf));
  WriteLn(StdErr, 'X error: ', PChar(@Buf[0]), ' (request ', E^.request_code, '.', E^.minor_code, ')');
  Inc(XErrors);
  Result := 0;
end;

procedure OnSignal(Sig: cint); cdecl;
begin
  if Sig = SIGUSR1 then WantShot := True else Quit := True;
end;

{ An FBConfig that can wrap a pixmap of this depth as a texture }
procedure ChoosePixmapConfig(Depth: Integer);
var
  Cfgs: PGLXFBConfig;
  N, I, V, Want: cint;
  Vi: PXVisualInfo;
  Attr: array[0..0] of cint = (0);

  function Get(C: TGLXFBConfig; A: cint): cint;
  begin
    Result := 0;
    if glXGetFBConfigAttrib(Dpy, C, A, Result) <> 0 then Result := 0;
  end;

begin
  Cfgs := glXChooseFBConfig(Dpy, Scr, @Attr[0], N);
  if Cfgs = nil then Die('no FBConfigs');
  for I := 0 to N - 1 do
  begin
    if (Get(Cfgs[I], GLX_DRAWABLE_TYPE) and GLX_PIXMAP_BIT) = 0 then Continue;
    if (Get(Cfgs[I], GLX_BIND_TO_TEXTURE_TARGETS_EXT) and GLX_TEXTURE_2D_BIT_EXT) = 0 then Continue;
    Vi := glXGetVisualFromFBConfig(Dpy, Cfgs[I]);
    if Vi = nil then Continue;
    V := Vi^.depth;
    XFree(Vi);
    if V <> Depth then Continue;
    if Depth = 32 then Want := GLX_BIND_TO_TEXTURE_RGBA_EXT else Want := GLX_BIND_TO_TEXTURE_RGB_EXT;
    if Get(Cfgs[I], Want) = 0 then Continue;
    PixCfg := Cfgs[I];
    if Depth = 32 then PixFormat := GLX_TEXTURE_FORMAT_RGBA_EXT else PixFormat := GLX_TEXTURE_FORMAT_RGB_EXT;
    { Mesa answers -1 (don't care) and puts the top row at t = 0, so any
      non-zero value counts as inverted }
    YInverted := Get(Cfgs[I], GLX_Y_INVERTED_EXT) <> 0;
    XFree(Cfgs);
    Exit;
  end;
  Die(Format('no texture-from-pixmap FBConfig for depth %d', [Depth]));
end;

procedure DropPixmap;
begin
  if GlxPix <> 0 then
  begin
    glBindTexture(GL_TEXTURE_2D, Tex);
    glXReleaseTexImageEXT(Dpy, GlxPix, GLX_FRONT_LEFT_EXT);
    glXDestroyPixmap(Dpy, GlxPix);
    GlxPix := 0;
  end;
  if Pix <> 0 then XFreePixmap(Dpy, Pix);
  Pix := 0;
end;

{ A window gets a new backing pixmap on every map and resize }
procedure NewPixmap;
var
  A: TXWindowAttributes;
  Attr: array[0..4] of cint;
begin
  DropPixmap;
  if XGetWindowAttributes(Dpy, Target, @A) = 0 then Die('target window is gone');
  if A.map_state <> IsViewable then Exit;
  TW := A.width + 2 * A.border_width;
  TH := A.height + 2 * A.border_width;
  Pix := XCompositeNameWindowPixmap(Dpy, Target);
  Attr[0] := GLX_TEXTURE_TARGET_EXT; Attr[1] := GLX_TEXTURE_2D_EXT;
  Attr[2] := GLX_TEXTURE_FORMAT_EXT; Attr[3] := PixFormat;
  Attr[4] := 0;
  GlxPix := glXCreatePixmap(Dpy, PixCfg, Pix, @Attr[0]);
  WriteLn('pixmap ', TW, 'x', TH);
end;

{ Strict binding: rebind after damage so the texture shows current contents }
procedure BindContents;
begin
  if GlxPix = 0 then Exit;
  glBindTexture(GL_TEXTURE_2D, Tex);
  glXReleaseTexImageEXT(Dpy, GlxPix, GLX_FRONT_LEFT_EXT);
  glXBindTexImageEXT(Dpy, GlxPix, GLX_FRONT_LEFT_EXT, nil);
end;

procedure Draw(Angle: Double);
var
  I, J, K: Integer;
  S, U, V, HalfW, HalfH, Dist: Double;
begin
  glViewport(0, 0, WinW, WinH);
  glClearColor(0.15, 0.15, 0.2, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  if GlxPix <> 0 then
  begin
    { one unit = one pixel at z = 0, so angle 0 is an exact 1:1 copy }
    Dist := 1200;
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity;
    glFrustum(-WinW / 2 * 0.5, WinW / 2 * 0.5, -WinH / 2 * 0.5, WinH / 2 * 0.5, Dist * 0.5, Dist * 3);
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity;
    glTranslated(0, 0, -Dist);
    glRotated(Angle, 0, 1, 0);
    HalfW := TW / 2; HalfH := TH / 2;
    glEnable(GL_TEXTURE_2D);
    glBindTexture(GL_TEXTURE_2D, Tex);
    glColor4f(1, 1, 1, 1);
    for J := 0 to Grid - 1 do
    begin
      glBegin(GL_TRIANGLE_STRIP);
      for I := 0 to Grid do
        for K := 0 to 1 do
        begin
          U := I / Grid;
          S := (J + K) / Grid;                { 0 = top row of the window }
          if YInverted then V := S else V := 1 - S;
          glTexCoord2d(U, V);
          glVertex3d(-HalfW + U * TW, HalfH - S * TH, 0);
        end;
      glEnd;
    end;
  end;
end;

procedure WriteShot(const Name: string);
var
  Buf: array of Byte;
  F: File;
  Head: AnsiString;
  Row: Integer;
begin
  SetLength(Buf, WinW * WinH * 3);
  glPixelStorei(GL_PACK_ALIGNMENT, 1);
  glReadPixels(0, 0, WinW, WinH, GL_RGB, GL_UNSIGNED_BYTE, @Buf[0]);
  Assign(F, Name);
  Rewrite(F, 1);
  Head := Format('P6'#10'%d %d'#10'255'#10, [WinW, WinH]);
  BlockWrite(F, Head[1], Length(Head));
  for Row := WinH - 1 downto 0 do
    BlockWrite(F, Buf[Row * WinW * 3], WinW * 3);
  Close(F);
  WriteLn('shot ', Name);
end;

procedure MakeOwnWindow;
var
  Attr: array[0..10] of cint = (GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_RENDER_TYPE, GLX_RGBA_BIT,
    GLX_DOUBLEBUFFER, 1, GLX_X_RENDERABLE, 1, GLX_RED_SIZE, 8, 0);
  Cfgs: PGLXFBConfig;
  N: cint;
  Vi: PXVisualInfo;
  Swa: TXSetWindowAttributes;
begin
  Cfgs := glXChooseFBConfig(Dpy, Scr, @Attr[0], N);
  if (Cfgs = nil) or (N = 0) then Die('no window FBConfig');
  Vi := glXGetVisualFromFBConfig(Dpy, Cfgs[0]);
  FillChar(Swa, SizeOf(Swa), 0);
  Swa.colormap := XCreateColormap(Dpy, RootWindow(Dpy, Scr), Vi^.visual, AllocNone);
  Own := XCreateWindow(Dpy, RootWindow(Dpy, Scr), 450, 50, WinW, WinH, 0, Vi^.depth, InputOutput,
    Vi^.visual, CWColormap or CWBorderPixel, @Swa);
  XStoreName(Dpy, Own, 'tcspike');
  XMapWindow(Dpy, Own);
  Ctx := glXCreateNewContext(Dpy, Cfgs[0], GLX_RGBA_TYPE, nil, True);
  if (Ctx = nil) or not glXMakeCurrent(Dpy, Own, Ctx) then Die('cannot create GL context');
  XFree(Vi);
  XFree(Cfgs);
end;

var
  I, Shots: Integer;
  FixedAngle: Double = NaN;
  Angle: Double;
  Prefix: string = '';
  Ev: TXEvent;
  A: TXWindowAttributes;
  Dirty, Resized: Boolean;
  Start: QWord;
  Major, Minor, CompBase: cint;
begin
  { Mesa raises FPU exceptions that FPC leaves enabled }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Target := 0;
  I := 1;
  while I < ParamCount do
  begin
    if ParamStr(I) = '--id' then Target := StrToQWord(StringReplace(ParamStr(I + 1), '0x', '$', []))
    else if ParamStr(I) = '--angle' then FixedAngle := StrToFloat(ParamStr(I + 1))
    else if ParamStr(I) = '--shot' then Prefix := ParamStr(I + 1)
    else Die('unknown option ' + ParamStr(I));
    Inc(I, 2);
  end;
  if Target = 0 then Die('usage: tcspike --id WINDOW [--angle DEG] [--shot PREFIX]');

  Dpy := XOpenDisplay(nil);
  if Dpy = nil then Die('cannot open display');
  Scr := DefaultScreen(Dpy);
  XSetErrorHandler(@OnXError);
  if XCompositeQueryExtension(Dpy, @CompBase, @ErrorBase) = 0 then Die('no Composite extension');
  Major := 0; Minor := 4;
  XCompositeQueryVersion(Dpy, @Major, @Minor);
  if (Major = 0) and (Minor < 2) then Die('Composite too old');
  if XDamageQueryExtension(Dpy, @DamageBase, @ErrorBase) = 0 then Die('no Damage extension');
  if XGetWindowAttributes(Dpy, Target, @A) = 0 then Die('no such window');

  MakeOwnWindow;
  if not LoadTexFromPixmap(Dpy, Scr) then Die('no GLX_EXT_texture_from_pixmap');
  WriteLn('renderer: ', PChar(glGetString(GL_RENDERER)));
  ChoosePixmapConfig(A.depth);
  WriteLn('target depth ', A.depth, ', y inverted ', YInverted);

  glGenTextures(1, @Tex);
  glBindTexture(GL_TEXTURE_2D, Tex);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);

  { automatic redirection coexists with a running compositor's manual one }
  XCompositeRedirectWindow(Dpy, Target, CompositeRedirectAutomatic);
  XSelectInput(Dpy, Target, StructureNotifyMask);
  Damage := XDamageCreate(Dpy, Target, XDamageReportNonEmpty);
  NewPixmap;

  FpSignal(SIGUSR1, @OnSignal);
  FpSignal(SIGINT, @OnSignal);
  FpSignal(SIGTERM, @OnSignal);

  Dirty := True;
  Shots := 0;
  Start := GetTickCount64;
  while not Quit do
  begin
    Resized := False;
    while XPending(Dpy) > 0 do
    begin
      XNextEvent(Dpy, @Ev);
      if Ev._type = DamageBase + XDamageNotify then Dirty := True
      else if (Ev._type = ConfigureNotify) and (Ev.xconfigure.window = Target) then
      begin
        if (Ev.xconfigure.width + 2 * Ev.xconfigure.border_width <> TW) or
           (Ev.xconfigure.height + 2 * Ev.xconfigure.border_width <> TH) then Resized := True;
      end
      else if (Ev._type = MapNotify) and (Ev.xmap.window = Target) then Resized := True
      else if (Ev._type = DestroyNotify) and (Ev.xdestroywindow.window = Target) then
      begin
        WriteLn('target destroyed');
        Quit := True;
      end;
      { unmapped: the old pixmap stays valid, which is what close and
        minimize animations will draw }
    end;
    if Quit then Break;
    if Resized then begin NewPixmap; Dirty := True; end;
    if Dirty then
    begin
      { subtract first, so drawing that lands during the rebind reports again }
      XDamageSubtract(Dpy, Damage, None, None);
      BindContents;
      Dirty := False;
    end;
    if IsNan(FixedAngle) then Angle := 40 * Sin((GetTickCount64 - Start) / 1000)
    else Angle := FixedAngle;
    Draw(Angle);
    if WantShot and (Prefix <> '') then
    begin
      WantShot := False;
      Inc(Shots);
      WriteShot(Format('%s-%d.ppm', [Prefix, Shots]));
    end;
    glXSwapBuffers(Dpy, Own);
    Sleep(10);
  end;

  DropPixmap;
  glXMakeCurrent(Dpy, None, nil);
  glXDestroyContext(Dpy, Ctx);
  XCloseDisplay(Dpy);
  WriteLn('X errors: ', XErrors);
end.
