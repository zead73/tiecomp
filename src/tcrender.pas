unit tcrender;

{ GL side: the output window inside the Composite overlay, one texture per
  window through GLX_EXT_texture_from_pixmap, and the frame painter. Windows
  are drawn as grids in screen pixels, so effects can later move the points. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, ctypes, x, xlib, xutil, xatom, gl, glext, glx, tcxext, tcwins, tcanim, tcwobble, tclog;

type
  TPixConfig = record
    Looked, Found, YInverted: Boolean;
    Config: TGLXFBConfig;
    Format: cint;
  end;

  TRenderer = class
  private
    FDpy: PDisplay;
    FScr: cint;
    FRoot, FOverlay, FOut: TWindow;
    FCtx: TGLXContext;
    FWidth, FHeight: Integer;
    FProg, FVao, FVbo: GLuint;
    uScreen, uRect, uSub, uFlip, uAlpha, uOpacity, uAnim, uWobbly, uNodes: GLint;
    FRead: GLuint;           { framebuffer the contents are copied through }
    FCopyReported: array[Boolean] of Boolean;   { by "has alpha" }
    FVerts: Integer;
    FMeshVao, FMeshVbo: GLuint;    { the finely divided quad wobbling windows use }
    FMeshVerts: Integer;
    FBent: Boolean;                { the window being drawn is wobbling }
    FConfigs: array[0..32] of TPixConfig;
    FRootWin: TWin;          { the wallpaper, dressed up as a window }
    FRootAtoms: array[0..1] of TAtom;
    procedure ClickThrough(W: TWindow);
    procedure MakeOutput;
    procedure MakeProgram;
    procedure MakeMesh(Cells: Integer; out Vao, Vbo: GLuint; out Verts: Integer);
    function PixConfig(Depth: Integer): TPixConfig;
    procedure DropPixmap(W: TWin);
    function Wrap(W: TWin; Pix: TPixmap; Depth: Integer): Boolean;
    procedure Prepare(Wins: TWinList; W: TWin);
    procedure Snapshot(W: TWin);
    procedure Quad(W: TWin; SubX, SubY, SubW, SubH: Integer);
  public
    constructor Create(Dpy: PDisplay; Width, Height: Integer);
    procedure Forget(W: TWin);
    procedure Resize(Width, Height: Integer);
    procedure LoadWallpaper;
    function IsWallpaperProperty(A: TAtom): Boolean;
  public
    KeepCopies: Boolean;     { some effect draws windows after they unmap }
    procedure Paint(Wins: TWinList);
    procedure Show;
    procedure Hide;
    destructor Destroy; override;
  end;

implementation

const
  WobbleCells = 24;     { per side, for a wobbling window }

  VertexSrc: PChar =
    '#version 330'#10 +
    'layout(location = 0) in vec2 aPos;'#10 +      { 0..1 over the sub-rectangle }
    'uniform vec2 uScreen;'#10 +
    'uniform vec4 uRect;'#10 +                     { window x y w h, screen pixels }
    'uniform vec4 uSub;'#10 +                      { part drawn, window pixels }
    'uniform vec2 uAnim;'#10 +                     { scale about the centre, drop }
    'out vec2 vTex;'#10 +
    'uniform bool uWobbly;'#10 +
    'uniform vec2 uNodes[16];'#10 +                { offsets, row by row }
    { a smooth curve through four values, for t in 0..1 }
    'vec4 weights(float u) {'#10 +
    '  return 0.5 * vec4(-u*u*u + 2.0*u*u - u, 3.0*u*u*u - 5.0*u*u + 2.0,'#10 +
    '                    -3.0*u*u*u + 4.0*u*u + u, u*u*u - u*u);'#10 +
    '}'#10 +
    { Catmull-Rom along one axis; beyond the ends the line is continued }
    'vec2 curve(vec2 p0, vec2 p1, vec2 p2, vec2 p3, float t) {'#10 +
    '  float x = clamp(t, 0.0, 1.0) * 3.0;'#10 +
    '  int s = int(min(floor(x), 2.0));'#10 +
    '  vec2 p[6] = vec2[6](2.0*p0 - p1, p0, p1, p2, p3, 2.0*p3 - p2);'#10 +
    '  vec4 w = weights(x - float(s));'#10 +
    '  return w.x*p[s] + w.y*p[s+1] + w.z*p[s+2] + w.w*p[s+3];'#10 +
    '}'#10 +
    'vec2 bend(vec2 t) {'#10 +
    '  vec2 r[4];'#10 +
    '  for (int j = 0; j < 4; j++)'#10 +
    '    r[j] = curve(uNodes[j*4], uNodes[j*4+1], uNodes[j*4+2], uNodes[j*4+3], t.x);'#10 +
    '  return curve(r[0], r[1], r[2], r[3], t.y);'#10 +
    '}'#10 +
    'void main() {'#10 +
    '  vec2 p = uSub.xy + aPos * uSub.zw;'#10 +
    '  vTex = p / uRect.zw;'#10 +
    '  vec2 c = uRect.zw * 0.5;'#10 +
    '  vec2 s = (uRect.xy + c + (p - c) * uAnim.x + vec2(0.0, uAnim.y)) / uScreen;'#10 +
    '  if (uWobbly) s += bend(vTex) / uScreen;'#10 +
    '  gl_Position = vec4(s.x * 2.0 - 1.0, 1.0 - s.y * 2.0, 0.0, 1.0);'#10 +
    '}'#10;

  { X ARGB contents are premultiplied, so opacity scales all four channels }
  FragmentSrc: PChar =
    '#version 330'#10 +
    'uniform sampler2D uTex;'#10 +
    'uniform bool uFlip;'#10 +
    'uniform bool uAlpha;'#10 +
    'uniform float uOpacity;'#10 +
    'in vec2 vTex;'#10 +
    'out vec4 colour;'#10 +
    'void main() {'#10 +
    '  vec2 t = uFlip ? vec2(vTex.x, 1.0 - vTex.y) : vTex;'#10 +
    '  vec4 c = texture(uTex, t);'#10 +
    '  if (!uAlpha) c.a = 1.0;'#10 +
    '  colour = c * uOpacity;'#10 +
    '}'#10;

constructor TRenderer.Create(Dpy: PDisplay; Width, Height: Integer);
begin
  FDpy := Dpy;
  FScr := DefaultScreen(Dpy);
  FRoot := RootWindow(Dpy, FScr);
  FWidth := Width;
  FHeight := Height;
  if not LoadGlxExtensions(Dpy, FScr) then Die('no GLX_EXT_texture_from_pixmap');
  MakeOutput;
  MakeProgram;
  FRootAtoms[0] := XInternAtom(Dpy, '_XROOTPMAP_ID', False);
  FRootAtoms[1] := XInternAtom(Dpy, 'ESETROOT_PMAP_ID', False);
  LoadWallpaper;
end;

{ An empty input region: pointer events fall through to the real windows }
procedure TRenderer.ClickThrough(W: TWindow);
var
  R: TXserverRegion;
begin
  R := XFixesCreateRegion(FDpy, nil, 0);
  XFixesSetWindowShapeRegion(FDpy, W, ShapeInput, 0, 0, R);
  XFixesDestroyRegion(FDpy, R);
end;

procedure TRenderer.MakeOutput;
var
  Attr: array[0..12] of cint = (GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_RENDER_TYPE, GLX_RGBA_BIT,
    GLX_DOUBLEBUFFER, 1, GLX_X_RENDERABLE, 1, GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, 0);
  Cfgs: PGLXFBConfig;
  N, I: cint;
  Vi: PXVisualInfo;
  Swa: TXSetWindowAttributes;
  Chosen: TGLXFBConfig = nil;
begin
  Cfgs := glXChooseFBConfig(FDpy, FScr, @Attr[0], N);
  if (Cfgs = nil) or (N = 0) then Die('no window FBConfig');
  Vi := nil;
  for I := 0 to N - 1 do
  begin
    Vi := glXGetVisualFromFBConfig(FDpy, Cfgs[I]);
    if (Vi <> nil) and (Vi^.depth = DefaultDepth(FDpy, FScr)) then
    begin
      Chosen := Cfgs[I];
      Break;
    end;
    if Vi <> nil then XFree(Vi);
  end;
  if Chosen = nil then Die('no FBConfig at the root depth');

  FOverlay := XCompositeGetOverlayWindow(FDpy, FRoot);
  if FOverlay = 0 then Die('no overlay window');
  ClickThrough(FOverlay);

  FillChar(Swa, SizeOf(Swa), 0);
  Swa.colormap := XCreateColormap(FDpy, FRoot, Vi^.visual, AllocNone);
  FOut := XCreateWindow(FDpy, FOverlay, 0, 0, FWidth, FHeight, 0, Vi^.depth, InputOutput, Vi^.visual,
    CWColormap or CWBorderPixel, @Swa);
  ClickThrough(FOut);
  XMapWindow(FDpy, FOut);

  FCtx := glXCreateNewContext(FDpy, Chosen, GLX_RGBA_TYPE, nil, True);
  if (FCtx = nil) or not glXMakeCurrent(FDpy, FOut, FCtx) then Die('cannot create a GL context');
  if Assigned(glXSwapIntervalEXT) then glXSwapIntervalEXT(FDpy, FOut, 1);
  XFree(Vi);
  XFree(Cfgs);
  Log('renderer: ' + string(PChar(glGetString(GL_RENDERER))));
end;

procedure TRenderer.MakeProgram;

  function Compile(Kind: GLenum; Src: PChar): GLuint;
  var
    Ok: GLint;
    Msg: array[0..1023] of Char;
  begin
    Result := glCreateShader(Kind);
    glShaderSource(Result, 1, @Src, nil);
    glCompileShader(Result);
    glGetShaderiv(Result, GL_COMPILE_STATUS, @Ok);
    if Ok = 0 then
    begin
      glGetShaderInfoLog(Result, SizeOf(Msg), nil, @Msg[0]);
      Die('shader: ' + string(PChar(@Msg[0])));
    end;
  end;

var
  V, F: GLuint;
  Ok: GLint;
begin
  Load_GL_version_2_0;
  Load_GL_version_3_0;
  if not (Assigned(glCreateShader) and Assigned(glGenVertexArrays)) then Die('OpenGL 3.3 is needed');
  V := Compile(GL_VERTEX_SHADER, VertexSrc);
  F := Compile(GL_FRAGMENT_SHADER, FragmentSrc);
  FProg := glCreateProgram();
  glAttachShader(FProg, V);
  glAttachShader(FProg, F);
  glLinkProgram(FProg);
  glGetProgramiv(FProg, GL_LINK_STATUS, @Ok);
  if Ok = 0 then Die('shader link failed');
  uScreen := glGetUniformLocation(FProg, 'uScreen');
  uRect := glGetUniformLocation(FProg, 'uRect');
  uSub := glGetUniformLocation(FProg, 'uSub');
  uFlip := glGetUniformLocation(FProg, 'uFlip');
  uAlpha := glGetUniformLocation(FProg, 'uAlpha');
  uOpacity := glGetUniformLocation(FProg, 'uOpacity');
  uAnim := glGetUniformLocation(FProg, 'uAnim');
  uWobbly := glGetUniformLocation(FProg, 'uWobbly');
  uNodes := glGetUniformLocation(FProg, 'uNodes');
  if not Assigned(glGenFramebuffers) then Die('framebuffer objects are needed');
  glGenFramebuffers(1, @FRead);
  MakeMesh(1, FVao, FVbo, FVerts);
  MakeMesh(WobbleCells, FMeshVao, FMeshVbo, FMeshVerts);
end;

{ A unit square cut into Cells x Cells pieces }
procedure TRenderer.MakeMesh(Cells: Integer; out Vao, Vbo: GLuint; out Verts: Integer);
var
  Pts: array of GLfloat;
  I, J, N: Integer;

  procedure Point(PX, PY: Integer);
  begin
    Pts[N] := PX / Cells;
    Pts[N + 1] := PY / Cells;
    Inc(N, 2);
  end;

begin
  SetLength(Pts, Cells * Cells * 12);
  N := 0;
  for J := 0 to Cells - 1 do
    for I := 0 to Cells - 1 do
    begin
      Point(I, J); Point(I + 1, J); Point(I, J + 1);
      Point(I, J + 1); Point(I + 1, J); Point(I + 1, J + 1);
    end;
  Verts := N div 2;
  glGenVertexArrays(1, @Vao);
  glBindVertexArray(Vao);
  glGenBuffers(1, @Vbo);
  glBindBuffer(GL_ARRAY_BUFFER, Vbo);
  glBufferData(GL_ARRAY_BUFFER, N * SizeOf(GLfloat), @Pts[0], GL_STATIC_DRAW);
  glEnableVertexAttribArray(0);
  glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nil);
end;

{ An FBConfig that can wrap a pixmap of this depth as a texture; cached }
function TRenderer.PixConfig(Depth: Integer): TPixConfig;
var
  Cfgs: PGLXFBConfig;
  N, I, Want: cint;
  D: Integer;
  Vi: PXVisualInfo;
  Attr: array[0..0] of cint = (0);

  function Get(C: TGLXFBConfig; A: cint): cint;
  begin
    Result := 0;
    if glXGetFBConfigAttrib(FDpy, C, A, Result) <> 0 then Result := 0;
  end;

begin
  if (Depth < 0) or (Depth > High(FConfigs)) then
  begin
    FillChar(Result, SizeOf(Result), 0);
    Exit;
  end;
  if FConfigs[Depth].Looked then Exit(FConfigs[Depth]);
  FConfigs[Depth].Looked := True;
  if Depth = 32 then Want := GLX_BIND_TO_TEXTURE_RGBA_EXT else Want := GLX_BIND_TO_TEXTURE_RGB_EXT;
  Cfgs := glXChooseFBConfig(FDpy, FScr, @Attr[0], N);
  if Cfgs <> nil then
    for I := 0 to N - 1 do
    begin
      if (Get(Cfgs[I], GLX_DRAWABLE_TYPE) and GLX_PIXMAP_BIT) = 0 then Continue;
      if (Get(Cfgs[I], GLX_BIND_TO_TEXTURE_TARGETS_EXT) and GLX_TEXTURE_2D_BIT_EXT) = 0 then Continue;
      if Get(Cfgs[I], Want) = 0 then Continue;
      Vi := glXGetVisualFromFBConfig(FDpy, Cfgs[I]);
      if Vi = nil then Continue;
      D := Vi^.depth;
      XFree(Vi);
      if D <> Depth then Continue;
      FConfigs[Depth].Found := True;
      FConfigs[Depth].Config := Cfgs[I];
      if Depth = 32 then FConfigs[Depth].Format := GLX_TEXTURE_FORMAT_RGBA_EXT
      else FConfigs[Depth].Format := GLX_TEXTURE_FORMAT_RGB_EXT;
      { Mesa answers -1 (don't care) and puts the top row at t = 0, so any
        non-zero value counts as inverted. glXQueryDrawable is wrong here. }
      FConfigs[Depth].YInverted := Get(Cfgs[I], GLX_Y_INVERTED_EXT) <> 0;
      Break;
    end;
  if Cfgs <> nil then XFree(Cfgs);
  if not FConfigs[Depth].Found then Log(Format('cannot texture depth %d windows', [Depth]));
  Result := FConfigs[Depth];
end;

procedure TRenderer.DropPixmap(W: TWin);
begin
  if W.GlxPix <> 0 then
  begin
    glBindTexture(GL_TEXTURE_2D, W.Tex);
    glXReleaseTexImageEXT(FDpy, W.GlxPix, GLX_FRONT_LEFT_EXT);
    glXDestroyPixmap(FDpy, W.GlxPix);
    W.GlxPix := 0;
  end;
  { the wallpaper pixmap belongs to whoever set it }
  if (W.Pix <> 0) and (W <> FRootWin) then XFreePixmap(FDpy, W.Pix);
  W.Pix := 0;
end;

procedure TRenderer.Forget(W: TWin);
begin
  DropPixmap(W);
  if W.Tex <> 0 then glDeleteTextures(1, @W.Tex);
  W.Tex := 0;
  if W.Copy <> 0 then glDeleteTextures(1, @W.Copy);
  W.Copy := 0;
end;

function TRenderer.Wrap(W: TWin; Pix: TPixmap; Depth: Integer): Boolean;
var
  C: TPixConfig;
  R: TWindow;
  X, Y: cint;
  PW, PH, PB, PD: cuint;
  Attr: array[0..4] of cint;
begin
  Result := False;
  C := PixConfig(Depth);
  if not C.Found then Exit;
  { naming fails if the window vanished: find out before GL sees the pixmap }
  if XGetGeometry(FDpy, Pix, @R, @X, @Y, @PW, @PH, @PB, @PD) = 0 then Exit;
  Attr[0] := GLX_TEXTURE_TARGET_EXT; Attr[1] := GLX_TEXTURE_2D_EXT;
  Attr[2] := GLX_TEXTURE_FORMAT_EXT; Attr[3] := C.Format;
  Attr[4] := 0;
  W.Pix := Pix;
  W.PixW := PW;
  W.PixH := PH;
  W.GlxPix := glXCreatePixmap(FDpy, C.Config, Pix, @Attr[0]);
  W.YInverted := C.YInverted;
  W.HasAlpha := Depth = 32;
  if W.Tex = 0 then
  begin
    glGenTextures(1, @W.Tex);
    glBindTexture(GL_TEXTURE_2D, W.Tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  end;
  glBindTexture(GL_TEXTURE_2D, W.Tex);
  glXBindTexImageEXT(FDpy, W.GlxPix, GLX_FRONT_LEFT_EXT, nil);
  W.TexStale := False;
  Result := True;
end;

procedure TRenderer.Prepare(Wins: TWinList; W: TWin);
var
  Named: TPixmap;
  Changed: Boolean;
begin
  Changed := W.PixStale or W.TexStale or (KeepCopies and (W.Copy = 0));
  if W.ShapeStale then Wins.RefreshShape(W);
  if W.TexStale then XDamageSubtract(FDpy, W.Damage, None, None);
  if W.PixStale then
  begin
    W.PixStale := False;
    DropPixmap(W);
    Named := XCompositeNameWindowPixmap(FDpy, W.Id);
    if not Wrap(W, Named, W.Depth) then XFreePixmap(FDpy, Named);
  end
  else if W.TexStale and (W.GlxPix <> 0) then
  begin
    { strict binding: rebind so the texture shows the current contents }
    glBindTexture(GL_TEXTURE_2D, W.Tex);
    glXReleaseTexImageEXT(FDpy, W.GlxPix, GLX_FRONT_LEFT_EXT);
    glXBindTexImageEXT(FDpy, W.GlxPix, GLX_FRONT_LEFT_EXT, nil);
  end;
  W.TexStale := False;
  if KeepCopies and Changed then Snapshot(W);
end;

{ Copies the bound pixmap into a texture of our own. Unmapping repaints a
  window's pixmap (a frame loses its client first), and on real hardware the
  bound texture follows, so animations draw this copy instead. }
procedure TRenderer.Snapshot(W: TWin);
var
  State, Err: GLenum;
begin
  if W.GlxPix = 0 then Exit;
  if W.Copy = 0 then
  begin
    glGenTextures(1, @W.Copy);
    W.CopyW := 0;
    glBindTexture(GL_TEXTURE_2D, W.Copy);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  end;
  glBindFramebuffer(GL_READ_FRAMEBUFFER, FRead);
  glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, W.Tex, 0);
  glBindTexture(GL_TEXTURE_2D, W.Copy);
  if (W.CopyW <> W.PixW) or (W.CopyH <> W.PixH) then
  begin
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W.PixW, W.PixH, 0, GL_RGBA, GL_UNSIGNED_BYTE, nil);
    W.CopyW := W.PixW;
    W.CopyH := W.PixH;
  end;
  State := glCheckFramebufferStatus(GL_READ_FRAMEBUFFER);
  while glGetError() <> GL_NO_ERROR do ;
  glCopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, W.PixW, W.PixH);
  Err := glGetError();
  { once per kind of window: whether this driver can copy a bound pixmap }
  if not FCopyReported[W.HasAlpha] then
  begin
    FCopyReported[W.HasAlpha] := True;
    Log(Format('window copy, alpha %d: framebuffer 0x%x, error 0x%x%s', [Ord(W.HasAlpha), State, Err,
      BoolToStr((State = GL_FRAMEBUFFER_COMPLETE) and (Err = GL_NO_ERROR), ' (ok)', ' (FAILED)')]));
  end;
  glBindFramebuffer(GL_READ_FRAMEBUFFER, 0);
end;

procedure TRenderer.Quad(W: TWin; SubX, SubY, SubW, SubH: Integer);
begin
  glUniform4f(uSub, SubX, SubY, SubW, SubH);
  if FBent then glDrawArrays(GL_TRIANGLES, 0, FMeshVerts)
  else glDrawArrays(GL_TRIANGLES, 0, FVerts);
end;

procedure TRenderer.LoadWallpaper;
var
  I: Integer;
  AType: TAtom;
  AFormat: cint;
  N, After: culong;
  Data: PByte;
  Pix: TPixmap = 0;
begin
  if FRootWin <> nil then
  begin
    Forget(FRootWin);
    FreeAndNil(FRootWin);
  end;
  for I := 0 to High(FRootAtoms) do
  begin
    Data := nil;
    if (XGetWindowProperty(FDpy, FRoot, FRootAtoms[I], 0, 1, False, XA_PIXMAP, @AType, @AFormat, @N, @After,
        @Data) = Success) and (Data <> nil) then
    begin
      if (AType = XA_PIXMAP) and (N = 1) then Pix := PCULong(Data)^;
      XFree(Data);
    end;
    if Pix <> 0 then Break;
  end;
  if Pix = 0 then Exit;
  FRootWin := TWin.Create;
  if not Wrap(FRootWin, Pix, DefaultDepth(FDpy, FScr)) then FreeAndNil(FRootWin)
  else
  begin
    { wallpapers smaller than the screen are tiled, as X does it }
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_REPEAT);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_REPEAT);
  end;
end;

function TRenderer.IsWallpaperProperty(A: TAtom): Boolean;
begin
  Result := (A = FRootAtoms[0]) or (A = FRootAtoms[1]);
end;

procedure TRenderer.Resize(Width, Height: Integer);
begin
  FWidth := Width;
  FHeight := Height;
  XResizeWindow(FDpy, FOut, Width, Height);
end;

procedure TRenderer.Paint(Wins: TWinList);
var
  I, J, Width, Height: Integer;
  Texture: GLuint;
  Live: Boolean;
  W: TWin;
  K: Integer;
  Offsets: array[0..Nodes * Nodes * 2 - 1] of GLfloat;
begin
  glViewport(0, 0, FWidth, FHeight);
  glClearColor(0.18, 0.2, 0.25, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  glUseProgram(FProg);
  glBindVertexArray(FVao);
  glUniform2f(uScreen, FWidth, FHeight);
  glUniform1f(uOpacity, 1);    { the wallpaper }
  glUniform2f(uAnim, 1, 0);
  glUniform1i(uWobbly, 0);
  FBent := False;
  glEnable(GL_BLEND);
  glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
  if FRootWin <> nil then
  begin
    glBindTexture(GL_TEXTURE_2D, FRootWin.Tex);
    { the rectangle is one tile; drawing past it repeats the texture }
    glUniform4f(uRect, 0, 0, FRootWin.PixW, FRootWin.PixH);
    glUniform1i(uFlip, Ord(not FRootWin.YInverted));
    glUniform1i(uAlpha, 0);
    Quad(FRootWin, 0, 0, FWidth, FHeight);
  end;
  for I := 0 to Wins.Count - 1 do
  begin
    W := Wins.At(I);
    if W.InputOnly or not W.Visible then Continue;
    { a bent window reaches outside its rectangle }
    if not W.Wobble.Active and
      ((W.X >= FWidth) or (W.Y >= FHeight) or (W.X + W.OuterW <= 0) or (W.Y + W.OuterH <= 0)) then Continue;
    { an unmapped window can only be drawn from what was kept of it }
    Live := W.Mapped and ((W.HeldAt = 0) or (W.Copy = 0));
    if Live then Prepare(Wins, W);
    if Live and (W.GlxPix <> 0) then
    begin
      Width := W.OuterW;
      Height := W.OuterH;
      Texture := W.Tex;
    end
    else if not Live and (W.Copy <> 0) then
    begin
      Width := W.CopyW;
      Height := W.CopyH;
      Texture := W.Copy;
    end
    else Continue;
    glBindTexture(GL_TEXTURE_2D, Texture);
    glUniform4f(uRect, W.X, W.Y, Width, Height);
    glUniform1i(uFlip, Ord(not W.YInverted));
    glUniform1i(uAlpha, Ord(W.HasAlpha));
    glUniform1f(uOpacity, W.Opacity);
    glUniform2f(uAnim, W.Cur.Scale, W.Cur.Dy);
    FBent := W.Wobble.Active;
    glUniform1i(uWobbly, Ord(FBent));
    if FBent then
    begin
      for K := 0 to Nodes * Nodes - 1 do
      begin
        Offsets[K * 2] := W.Wobble.Node[K mod Nodes, K div Nodes].X;
        Offsets[K * 2 + 1] := W.Wobble.Node[K mod Nodes, K div Nodes].Y;
      end;
      glUniform2fv(uNodes, Nodes * Nodes, @Offsets[0]);
      glBindVertexArray(FMeshVao);
    end
    else glBindVertexArray(FVao);
    { slides stay inside the window's own rectangle (GL counts from below) }
    if W.Anim.Kind in [akShow, akHide] then
    begin
      glEnable(GL_SCISSOR_TEST);
      glScissor(W.X, FHeight - W.Y - Height, Width, Height);
    end;
    { shape rectangles are relative to the inside of the border; what lies
      outside them in the pixmap is undefined and must not be drawn }
    if W.Shaped then
      for J := 0 to High(W.Rects) do
        Quad(W, W.Rects[J].x + W.Border, W.Rects[J].y + W.Border, W.Rects[J].width, W.Rects[J].height)
    else
      Quad(W, 0, 0, Width, Height);
    glDisable(GL_SCISSOR_TEST);
    Inc(W.Anim.Frames);
  end;
  glXSwapBuffers(FDpy, FOut);
end;

procedure TRenderer.Show;
begin
  XMapWindow(FDpy, FOverlay);
end;

procedure TRenderer.Hide;
begin
  XUnmapWindow(FDpy, FOverlay);
end;

destructor TRenderer.Destroy;
begin
  if FRootWin <> nil then
  begin
    Forget(FRootWin);
    FRootWin.Free;
  end;
  glXMakeCurrent(FDpy, None, nil);
  glXDestroyContext(FDpy, FCtx);
  XDestroyWindow(FDpy, FOut);
  XCompositeReleaseOverlayWindow(FDpy, FRoot);
  inherited;
end;

end.
