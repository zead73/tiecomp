unit tcrender;

{ GL side: the output window inside the Composite overlay, one texture per
  window through GLX_EXT_texture_from_pixmap, and the frame painter. Windows
  are drawn as grids in screen pixels, so effects can later move the points. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, ctypes, x, xlib, xutil, xatom, gl, glext, glx, tcxext, tcwins, tcanim, tcwobble, tcrules, tclog;

type
  TPixConfig = record
    Looked, Found, YInverted: Boolean;
    Config: TGLXFBConfig;
    Format: cint;
  end;

  { the look, set from the settings before painting }
  TStyle = record
    Corner, ShadowRadius, ShadowOpacity, ShadowX, ShadowY, Dim: Double;
    Blur: Integer;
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
    uMode, uCorner, uDim, uShadow, uShadowAlpha, uRim: GLint;
    FDownProg, FUpProg: GLuint;
    uDownSize, uDownStep, uUpSize, uUpStep, uDownRect, uUpRect: GLint;
    FCubeProg: GLuint;
    uAngle, uApothem, uDist, uScale, uExtent, uShade: GLint;
    FFaceTex, FFaceFbo: array of GLuint;
    FLevelTex, FLevelFbo: array[0..5] of GLuint;
    FLevelW, FLevelH: array[0..5] of Integer;
    FRead: GLuint;           { framebuffer the contents are copied through }
    FCopyReported: array[Boolean] of Boolean;   { by "has alpha" }
    FVerts: Integer;
    FMeshVao, FMeshVbo: GLuint;    { the finely divided quad wobbling windows use }
    FMeshVerts: Integer;
    FBent: Boolean;                { the window being drawn is wobbling }
    FConfigs: array[0..32] of TPixConfig;
    FRootWin: TWin;          { the wallpaper, dressed up as a window }
    FRootAtoms: array[0..1] of TAtom;
    FBackTex: GLuint;        { the picture behind the cube, 0 = none }
    FBackW, FBackH: Integer;
    FBackPath: string;
    FBackAge: LongInt;       { to notice the same file written again }
    procedure DrawBackdrop;
    procedure ClickThrough(W: TWindow);
    procedure MakeOutput;
    procedure MakeProgram;
    function Link(VertexCode, FragmentCode: PChar): GLuint;
    procedure MakeLevels;
    procedure BlurBehind(X0, Y0, X1, Y1: Integer; Target: GLuint);
    procedure Pieces(W: TWin; Width, Height: Integer);
    procedure DrawScene(Wins: TWinList; Target: GLuint; Desk: Integer);
    procedure MakeFaces(Count: Integer);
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
    Style: TStyle;
    { Desk >= 0 leaves out windows of other workspaces }
    procedure Paint(Wins: TWinList; Desk: Integer);
    { the turn from one workspace to another, Steps faces on (negative: back) }
    procedure PaintCube(Wins: TWinList; From, Steps, Desks: Integer; Progress, Zoom: Double);
    procedure DropFaces;
    { '' for the plain colour. Returns why a picture could not be used, and
      then keeps what was there before }
    function SetBackdrop(const Path: string): string;
    procedure Show;
    procedure Hide;
    destructor Destroy; override;
  end;

implementation

uses
  Classes, FPImage, FPReadPNG, FPReadJPEG, FPReadBMP;

const
  { what surrounds the cube without a picture, and shows through a
    transparent one }
  BackRed = 0.05; BackGreen = 0.06; BackBlue = 0.09;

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

  { Three jobs, by uMode: 0 a window, 1 its shadow, 2 the blurred background
    behind it. X ARGB contents are premultiplied, so opacity scales all four
    channels. Positions are in the window's own pixels, so rounded corners
    follow it when it is scaled or wobbles. }
  FragmentSrc: PChar =
    '#version 330'#10 +
    'uniform sampler2D uTex;'#10 +
    'uniform int uMode;'#10 +
    'uniform bool uFlip;'#10 +
    'uniform bool uAlpha;'#10 +
    'uniform float uOpacity;'#10 +
    'uniform float uDim;'#10 +
    'uniform float uCorner;'#10 +
    'uniform float uRim;'#10 +                     { band along the edge, pixels }
    'uniform vec4 uRect;'#10 +
    'uniform vec2 uScreen;'#10 +
    'uniform vec4 uShadow;'#10 +                   { radius, sigma, offset x y }
    'uniform float uShadowAlpha;'#10 +
    'in vec2 vTex;'#10 +
    'out vec4 colour;'#10 +
    { distance outside the rounded window, and how much of the pixel is inside }
    'float outline(vec2 p, vec2 size) {'#10 +
    '  vec2 q = abs(p - size * 0.5) - size * 0.5 + uCorner;'#10 +
    '  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uCorner;'#10 +
    '}'#10 +
    'float inside(vec2 p, vec2 size) { return clamp(0.5 - outline(p, size), 0.0, 1.0); }'#10 +
    'vec2 erf2(vec2 x) {'#10 +
    '  vec2 s = sign(x), a = abs(x);'#10 +
    '  x = 1.0 + (0.278393 + (0.230389 + 0.078108 * a * a) * a) * a;'#10 +
    '  x *= x;'#10 +
    '  return s - s / (x * x);'#10 +
    '}'#10 +
    'float bell(float x, float s) { return exp(-x * x / (2.0 * s * s)) / (2.5066283 * s); }'#10 +
    { a rounded box blurred by a gaussian: exact across, summed down }
    'float across(float x, float y, float s, float r, vec2 half_) {'#10 +
    '  float d = min(half_.y - r - abs(y), 0.0);'#10 +
    '  float w = half_.x - r + sqrt(max(0.0, r * r - d * d));'#10 +
    '  vec2 i = 0.5 + 0.5 * erf2((x + vec2(-w, w)) * (0.70710678 / s));'#10 +
    '  return i.y - i.x;'#10 +
    '}'#10 +
    'float blurred(vec2 p, vec2 size, float s, float r) {'#10 +
    '  vec2 half_ = size * 0.5;'#10 +
    '  p -= half_;'#10 +
    '  float lo = clamp(-3.0 * s, p.y - half_.y, p.y + half_.y);'#10 +
    '  float hi = clamp(3.0 * s, p.y - half_.y, p.y + half_.y);'#10 +
    '  float step_ = (hi - lo) / 8.0, y = lo + step_ * 0.5, v = 0.0;'#10 +
    '  for (int i = 0; i < 8; i++) { v += across(p.x, p.y - y, s, r, half_) * bell(y, s) * step_; y += step_; }'#10 +
    '  return v;'#10 +
    '}'#10 +
    'void main() {'#10 +
    '  vec2 p = vTex * uRect.zw;'#10 +
    '  if (uMode == 1) {'#10 +                      { cut out under the window itself }
    '    float under = inside(p, uRect.zw);'#10 +
    '    if (under >= 1.0) discard;'#10 +           { most of the quad: skip the sums }
    '    float a = blurred(p - uShadow.zw - uShadow.xx, uRect.zw, uShadow.y, uCorner);'#10 +
    '    colour = vec4(0.0, 0.0, 0.0, a * uShadowAlpha * (1.0 - under));'#10 +
    '    return;'#10 +
    '  }'#10 +
    '  vec4 c;'#10 +
    '  if (uMode == 2) c = vec4(texture(uTex, gl_FragCoord.xy / uScreen).rgb, 1.0);'#10 +
    '  else {'#10 +
    '    c = texture(uTex, uFlip ? vec2(vTex.x, 1.0 - vTex.y) : vTex);'#10 +
    '    if (!uAlpha) c.a = 1.0;'#10 +
    { as picom: a frame's side border is carried round the corners, in the
      colour of the middle of the left edge }
    '    if (uRim > 0.0 && uCorner > 0.0) {'#10 +
    '      vec4 b = texture(uTex, vec2(0.0, 0.5));'#10 +
    '      if (!uAlpha) b.a = 1.0;'#10 +
    '      c = mix(c, b, clamp(outline(p, uRect.zw) + uRim + 0.5, 0.0, 1.0));'#10 +
    '    }'#10 +
    '    c.rgb *= 1.0 - uDim;'#10 +
    '  }'#10 +
    '  colour = c * uOpacity * (uCorner > 0.0 ? inside(p, uRect.zw) : 1.0);'#10 +
    '}'#10;

  { blur passes draw a part of a smaller or larger copy of the screen }
  PassSrc: PChar =
    '#version 330'#10 +
    'layout(location = 0) in vec2 aPos;'#10 +
    'uniform vec4 uRect;'#10 +                     { part of the target, 0..1 }
    'void main() {'#10 +
    '  vec2 p = uRect.xy + aPos * uRect.zw;'#10 +
    '  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);'#10 +
    '}'#10;

  { dual kawase, with picom's sample pattern }
  DownSrc: PChar =
    '#version 330'#10 +
    'uniform sampler2D uTex;'#10 +
    'uniform vec2 uSize;'#10 +                     { of the source, pixels }
    'uniform float uStep;'#10 +
    'out vec4 colour;'#10 +
    'void main() {'#10 +
    '  vec2 uv = gl_FragCoord.xy * 2.0 / uSize, o = vec2(uStep) / uSize * 0.5;'#10 +
    '  vec4 s = texture(uTex, uv) * 4.0;'#10 +
    '  s += texture(uTex, uv - o) + texture(uTex, uv + o);'#10 +
    '  s += texture(uTex, uv + vec2(o.x, -o.y)) + texture(uTex, uv - vec2(o.x, -o.y));'#10 +
    '  colour = s / 8.0;'#10 +
    '}'#10;

  UpSrc: PChar =
    '#version 330'#10 +
    'uniform sampler2D uTex;'#10 +
    'uniform vec2 uSize;'#10 +
    'uniform float uStep;'#10 +
    'out vec4 colour;'#10 +
    'void main() {'#10 +
    '  vec2 uv = gl_FragCoord.xy * 0.5 / uSize, o = vec2(uStep) / uSize;'#10 +
    '  vec4 s = texture(uTex, uv + vec2(-o.x, 0.0)) + texture(uTex, uv + vec2(o.x, 0.0));'#10 +
    '  s += texture(uTex, uv + vec2(0.0, o.y)) + texture(uTex, uv + vec2(0.0, -o.y));'#10 +
    '  s += texture(uTex, uv + o * vec2(-0.5, 0.5)) * 2.0 + texture(uTex, uv + o * vec2(0.5, 0.5)) * 2.0;'#10 +
    '  s += texture(uTex, uv + o * vec2(0.5, -0.5)) * 2.0 + texture(uTex, uv + o * vec2(-0.5, -0.5)) * 2.0;'#10 +
    '  colour = s / 12.0;'#10 +
    '}'#10;

  { one side of the cube: a screen-sized quad turned about the vertical axis
    through the cube's middle, seen from Dist pixels in front of the side
    facing us, which therefore fills the screen exactly }
  CubeVertexSrc: PChar =
    '#version 330'#10 +
    'layout(location = 0) in vec2 aPos;'#10 +
    'uniform vec2 uExtent;'#10 +
    'uniform float uAngle, uApothem, uDist, uScale;'#10 +
    'out vec2 vTex;'#10 +
    'void main() {'#10 +
    '  vec3 p = vec3((aPos - 0.5) * uExtent, uApothem);'#10 +
    '  float c = cos(uAngle), s = sin(uAngle);'#10 +
    '  vec3 q = vec3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c - uApothem);'#10 +
    '  gl_Position = vec4(q.xy * uScale / (uExtent * 0.5), 0.0, (uDist - q.z) / uDist);'#10 +
    '  vTex = vec2(aPos.x, aPos.y);'#10 +
    '}'#10;

  CubeFragmentSrc: PChar =
    '#version 330'#10 +
    'uniform sampler2D uTex;'#10 +
    'uniform float uShade;'#10 +
    'in vec2 vTex;'#10 +
    'out vec4 colour;'#10 +
    'void main() { colour = vec4(texture(uTex, vTex).rgb * uShade, 1.0); }'#10;

  { picom's blur levels: halvings and sample offset for strength 1..10 }
  Halvings: array[1..10] of Integer = (1, 1, 2, 2, 2, 3, 3, 3, 3, 4);
  Offsets_: array[1..10] of Single = (1.25, 2.25, 2.0, 3.0, 4.25, 2.5, 3.25, 4.25, 5.5, 3.25);

{ The gaussian picom uses for a shadow radius: as wide as keeps the weight at
  the kernel's edge, R pixels out, at half of one colour step. }
function ShadowSigma(R: Double): Double;
var
  Lo, Hi, S, Sum: Double;
  I, K, N: Integer;
begin
  N := Max(1, Round(R));
  Lo := 0.1;
  Hi := 2 * N;
  for I := 1 to 40 do
  begin
    S := (Lo + Hi) / 2;
    Sum := 0;
    for K := -N to N do Sum := Sum + Exp(-K * K / (2 * S * S));
    if Exp(-N * N / (2 * S * S)) / Sum > 0.5 / 256 then Hi := S else Lo := S;
  end;
  Result := (Lo + Hi) / 2;
end;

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

function TRenderer.Link(VertexCode, FragmentCode: PChar): GLuint;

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
  Ok: GLint;
begin
  Result := glCreateProgram();
  glAttachShader(Result, Compile(GL_VERTEX_SHADER, VertexCode));
  glAttachShader(Result, Compile(GL_FRAGMENT_SHADER, FragmentCode));
  glLinkProgram(Result);
  glGetProgramiv(Result, GL_LINK_STATUS, @Ok);
  if Ok = 0 then Die('shader link failed');
end;

procedure TRenderer.MakeProgram;
begin
  Load_GL_version_2_0;
  Load_GL_version_3_0;
  if not (Assigned(glCreateShader) and Assigned(glGenVertexArrays)) then Die('OpenGL 3.3 is needed');
  FProg := Link(VertexSrc, FragmentSrc);
  uScreen := glGetUniformLocation(FProg, 'uScreen');
  uRect := glGetUniformLocation(FProg, 'uRect');
  uSub := glGetUniformLocation(FProg, 'uSub');
  uFlip := glGetUniformLocation(FProg, 'uFlip');
  uAlpha := glGetUniformLocation(FProg, 'uAlpha');
  uOpacity := glGetUniformLocation(FProg, 'uOpacity');
  uAnim := glGetUniformLocation(FProg, 'uAnim');
  uWobbly := glGetUniformLocation(FProg, 'uWobbly');
  uNodes := glGetUniformLocation(FProg, 'uNodes');
  uMode := glGetUniformLocation(FProg, 'uMode');
  uCorner := glGetUniformLocation(FProg, 'uCorner');
  uDim := glGetUniformLocation(FProg, 'uDim');
  uShadow := glGetUniformLocation(FProg, 'uShadow');
  uShadowAlpha := glGetUniformLocation(FProg, 'uShadowAlpha');
  uRim := glGetUniformLocation(FProg, 'uRim');
  FDownProg := Link(PassSrc, DownSrc);
  uDownRect := glGetUniformLocation(FDownProg, 'uRect');
  uDownSize := glGetUniformLocation(FDownProg, 'uSize');
  uDownStep := glGetUniformLocation(FDownProg, 'uStep');
  FUpProg := Link(PassSrc, UpSrc);
  uUpRect := glGetUniformLocation(FUpProg, 'uRect');
  uUpSize := glGetUniformLocation(FUpProg, 'uSize');
  uUpStep := glGetUniformLocation(FUpProg, 'uStep');
  FCubeProg := Link(CubeVertexSrc, CubeFragmentSrc);
  uAngle := glGetUniformLocation(FCubeProg, 'uAngle');
  uApothem := glGetUniformLocation(FCubeProg, 'uApothem');
  uDist := glGetUniformLocation(FCubeProg, 'uDist');
  uScale := glGetUniformLocation(FCubeProg, 'uScale');
  uExtent := glGetUniformLocation(FCubeProg, 'uExtent');
  uShade := glGetUniformLocation(FCubeProg, 'uShade');
  if not Assigned(glGenFramebuffers) then Die('framebuffer objects are needed');
  glGenFramebuffers(1, @FRead);
  MakeMesh(1, FVao, FVbo, FVerts);
  MakeMesh(WobbleCells, FMeshVao, FMeshVbo, FMeshVerts);
  glGenTextures(6, @FLevelTex[0]);
  glGenFramebuffers(6, @FLevelFbo[0]);
  MakeLevels;
end;

{ Copies of the screen at full, half, quarter... size for blurring }
procedure TRenderer.MakeLevels;
var
  I: Integer;
begin
  for I := 0 to High(FLevelTex) do
  begin
    FLevelW[I] := Max(1, (FWidth + (1 shl I) - 1) shr I);
    FLevelH[I] := Max(1, (FHeight + (1 shl I) - 1) shr I);
    glBindTexture(GL_TEXTURE_2D, FLevelTex[I]);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, FLevelW[I], FLevelH[I], 0, GL_RGBA, GL_UNSIGNED_BYTE, nil);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glBindFramebuffer(GL_FRAMEBUFFER, FLevelFbo[I]);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, FLevelTex[I], 0);
  end;
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
end;

{ Leaves in level 0 a blurred copy of what Target shows in X0..X1, Y0..Y1
  (GL coordinates, from the bottom). The part copied is wider than that, so
  nothing stale from outside it is sampled in. }
procedure TRenderer.BlurBehind(X0, Y0, X1, Y1: Integer; Target: GLuint);
var
  N, I, Margin, AX, AY, BX, BY: Integer;
  Offset: Single;

  procedure Pass(Prog: GLuint; Source, Dest: Integer; RectAt, SizeAt, StepAt: GLint);
  var
    PX0, PY0, PX1, PY1: Integer;
  begin
    PX0 := AX shr Dest;
    PY0 := AY shr Dest;
    PX1 := Min(FLevelW[Dest], (BX + (1 shl Dest) - 1) shr Dest);
    PY1 := Min(FLevelH[Dest], (BY + (1 shl Dest) - 1) shr Dest);
    glBindFramebuffer(GL_FRAMEBUFFER, FLevelFbo[Dest]);
    glViewport(0, 0, FLevelW[Dest], FLevelH[Dest]);
    glUseProgram(Prog);
    glBindTexture(GL_TEXTURE_2D, FLevelTex[Source]);
    glUniform4f(RectAt, PX0 / FLevelW[Dest], PY0 / FLevelH[Dest], (PX1 - PX0) / FLevelW[Dest],
      (PY1 - PY0) / FLevelH[Dest]);
    glUniform2f(SizeAt, FLevelW[Source], FLevelH[Source]);
    glUniform1f(StepAt, Offset);
    glDrawArrays(GL_TRIANGLES, 0, FVerts);
  end;

begin
  N := Halvings[Style.Blur];
  Offset := Offsets_[Style.Blur];
  Margin := (1 shl N) * 2 * Ceil(Offset) + 1;
  AX := Max(0, X0 - Margin);
  AY := Max(0, Y0 - Margin);
  BX := Min(FWidth, X1 + Margin);
  BY := Min(FHeight, Y1 + Margin);
  if (BX <= AX) or (BY <= AY) then Exit;
  glBindFramebuffer(GL_READ_FRAMEBUFFER, Target);
  glBindTexture(GL_TEXTURE_2D, FLevelTex[0]);
  glCopyTexSubImage2D(GL_TEXTURE_2D, 0, AX, AY, AX, AY, BX - AX, BY - AY);
  glDisable(GL_BLEND);
  glDisable(GL_SCISSOR_TEST);
  glBindVertexArray(FVao);
  for I := 1 to N do Pass(FDownProg, I - 1, I, uDownRect, uDownSize, uDownStep);
  for I := N downto 1 do Pass(FUpProg, I, I - 1, uUpRect, uUpSize, uUpStep);
  glBindFramebuffer(GL_FRAMEBUFFER, Target);
  glViewport(0, 0, FWidth, FHeight);
  glUseProgram(FProg);
  glEnable(GL_BLEND);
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
  MakeLevels;
  DropFaces;
end;

{ Draws the window's rectangle, or the parts of it its shape allows. Shape
  rectangles are relative to the inside of the border; what lies outside them
  in the pixmap is undefined and must not be drawn. }
procedure TRenderer.Pieces(W: TWin; Width, Height: Integer);
var
  J: Integer;
begin
  if W.Shaped then
    for J := 0 to High(W.Rects) do
      Quad(W, W.Rects[J].x + W.Border, W.Rects[J].y + W.Border, W.Rects[J].width, W.Rects[J].height)
  else
    Quad(W, 0, 0, Width, Height);
end;

{ The wallpaper and the windows, bottom up, into the framebuffer Target }
procedure TRenderer.DrawScene(Wins: TWinList; Target: GLuint; Desk: Integer);
var
  I, K, Width, Height, Reach, Radius, GX0, GY0, GX1, GY1: Integer;
  Texture: GLuint;
  Live, Slides, Translucent: Boolean;
  W: TWin;
  Corner, Sigma, Bend, Alpha: Double;
  Offsets: array[0..Nodes * Nodes * 2 - 1] of GLfloat;
begin
  glBindFramebuffer(GL_FRAMEBUFFER, Target);
  glViewport(0, 0, FWidth, FHeight);
  glClearColor(0.18, 0.2, 0.25, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  glUseProgram(FProg);
  glBindVertexArray(FVao);
  glUniform2f(uScreen, FWidth, FHeight);
  glUniform1f(uOpacity, 1);    { the wallpaper }
  glUniform2f(uAnim, 1, 0);
  glUniform1i(uWobbly, 0);
  glUniform1i(uMode, 0);
  glUniform1f(uCorner, 0);
  glUniform1f(uDim, 0);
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
  Radius := Round(Style.ShadowRadius);
  if Radius > 0 then Sigma := ShadowSigma(Radius) else Sigma := 1;
  Reach := 0;
  if Radius > 0 then Reach := 2 * Radius + Round(Max(Abs(Style.ShadowX), Abs(Style.ShadowY)));
  for I := 0 to Wins.Count - 1 do
  begin
    W := Wins.At(I);
    if W.InputOnly or not W.Visible then Continue;
    if (Desk >= 0) and W.Mapped and (W.Desktop >= 0) and (W.Desktop <> Desk) then Continue;
    { an invisible window leaves no shadow and blurs nothing }
    if W.Opacity < 1 / 512 then
    begin
      Inc(W.Anim.Frames);
      Continue;
    end;
    { a bent window reaches outside its rectangle, a shadow further still }
    if not W.Wobble.Active and ((W.X - Reach >= FWidth) or (W.Y - Reach >= FHeight)
      or (W.X + W.OuterW + Reach <= 0) or (W.Y + W.OuterH + Reach <= 0)) then Continue;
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
    { fullscreen windows are not rounded }
    Corner := Style.Corner;
    if not W.Style.Corners or ((W.X <= 0) and (W.Y <= 0) and (W.X + Width >= FWidth)
      and (W.Y + Height >= FHeight)) then Corner := 0;
    Corner := Min(Corner, Min(Width, Height) / 2);
    glUniform4f(uRect, W.X, W.Y, Width, Height);
    glUniform1f(uCorner, Corner);
    glUniform2f(uAnim, W.Cur.Scale, W.Cur.Dy);
    FBent := W.Wobble.Active;
    glUniform1i(uWobbly, Ord(FBent));
    Bend := 0;
    if FBent then
    begin
      for K := 0 to Nodes * Nodes - 1 do
      begin
        Offsets[K * 2] := W.Wobble.Node[K mod Nodes, K div Nodes].X;
        Offsets[K * 2 + 1] := W.Wobble.Node[K mod Nodes, K div Nodes].Y;
        Bend := Max(Bend, Max(Abs(Offsets[K * 2]), Abs(Offsets[K * 2 + 1])));
      end;
      glUniform2fv(uNodes, Nodes * Nodes, @Offsets[0]);
      glBindVertexArray(FMeshVao);
    end
    else glBindVertexArray(FVao);
    { slides stay inside the window's own rectangle (GL counts from below) }
    Slides := W.Anim.Kind in [akShow, akHide];
    if Slides then
    begin
      glEnable(GL_SCISSOR_TEST);
      glScissor(W.X, FHeight - W.Y - Height, Width, Height);
    end;

    { the blur comes first, so that this window's shadow is not blurred into it }
    Translucent := W.HasAlpha or (W.Opacity < 0.999);
    if (Style.Blur > 0) and W.Style.Blur and Translucent then
    begin
      GX0 := Floor(W.X - Bend); GX1 := Ceil(W.X + Width + Bend);
      GY0 := Floor(FHeight - W.Y - Height - Bend - Abs(W.Cur.Dy));
      GY1 := Ceil(FHeight - W.Y + Bend + Abs(W.Cur.Dy));
      BlurBehind(GX0, GY0, GX1, GY1, Target);
      if Slides then glEnable(GL_SCISSOR_TEST);
      if FBent then glBindVertexArray(FMeshVao) else glBindVertexArray(FVao);
      glBindTexture(GL_TEXTURE_2D, FLevelTex[0]);
      glUniform1i(uMode, 2);
      { the blur fades with the window's animation, not its opacity setting }
      Alpha := W.Cur.Alpha;
      glUniform1f(uOpacity, Alpha);
      Pieces(W, Width, Height);
    end;

    if (Radius > 0) and W.Style.Shadow then
    begin
      glUniform1i(uMode, 1);
      glUniform4f(uShadow, Radius, Sigma, Style.ShadowX, Style.ShadowY);
      glUniform1f(uShadowAlpha, Style.ShadowOpacity * W.Opacity);
      { picom's placing: the offset locates the shadow's top left corner }
      Quad(W, Round(Style.ShadowX), Round(Style.ShadowY), Width + 2 * Radius, Height + 2 * Radius);
    end;

    glBindTexture(GL_TEXTURE_2D, Texture);
    glUniform1i(uMode, 0);
    glUniform1i(uFlip, Ord(not W.YInverted));
    glUniform1i(uAlpha, Ord(W.HasAlpha));
    glUniform1f(uOpacity, W.Opacity);
    { picom drops the band when it is wider than the corner }
    if W.Rim <= Corner then glUniform1f(uRim, W.Rim) else glUniform1f(uRim, 0);
    { as picom: the dimming weakens with the window's own opacity }
    if W.Dimmed then glUniform1f(uDim, Style.Dim * W.Opacity) else glUniform1f(uDim, 0);
    Pieces(W, Width, Height);
    glDisable(GL_SCISSOR_TEST);
    Inc(W.Anim.Frames);
  end;
end;

procedure TRenderer.Paint(Wins: TWinList; Desk: Integer);
begin
  DrawScene(Wins, 0, Desk);
  glXSwapBuffers(FDpy, FOut);
end;

{ Screen-sized targets to draw workspaces into; kept only while turning }
procedure TRenderer.MakeFaces(Count: Integer);
var
  I, Have: Integer;
begin
  Have := Length(FFaceTex);
  if Count <= Have then Exit;
  SetLength(FFaceTex, Count);
  SetLength(FFaceFbo, Count);
  for I := Have to Count - 1 do
  begin
    glGenTextures(1, @FFaceTex[I]);
    glBindTexture(GL_TEXTURE_2D, FFaceTex[I]);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, FWidth, FHeight, 0, GL_RGBA, GL_UNSIGNED_BYTE, nil);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glGenFramebuffers(1, @FFaceFbo[I]);
    glBindFramebuffer(GL_FRAMEBUFFER, FFaceFbo[I]);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, FFaceTex[I], 0);
  end;
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
end;

procedure TRenderer.DropFaces;
var
  I: Integer;
begin
  for I := 0 to High(FFaceTex) do
  begin
    glDeleteFramebuffers(1, @FFaceFbo[I]);
    glDeleteTextures(1, @FFaceTex[I]);
  end;
  SetLength(FFaceTex, 0);
  SetLength(FFaceFbo, 0);
end;

function TRenderer.SetBackdrop(const Path: string): string;
var
  Stream: TFileStream;
  Img: TFPMemoryImage;
  Pixels: PByte;
  P: PByte;
  C: TFPColor;
  X, Y, Age: Integer;
  Most: GLint;
  Tex: GLuint;

  { one channel over the plain colour, as much as the pixel is opaque }
  function Over(Value: Word; Back: Double): Byte;
  begin
    Result := Round((Value / 65535 * C.Alpha / 65535 + Back * (1 - C.Alpha / 65535)) * 255);
  end;

begin
  Result := '';
  if Path = '' then
  begin
    if FBackTex <> 0 then glDeleteTextures(1, @FBackTex);
    FBackTex := 0;
    FBackPath := '';
    Exit;
  end;
  Age := FileAge(Path);
  if (FBackTex <> 0) and (Path = FBackPath) and (Age = FBackAge) then Exit;
  Stream := nil;
  Img := nil;
  Pixels := nil;
  try
    try
      Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
      Img := TFPMemoryImage.Create(0, 0);
      Img.UsePalette := False;
      { the kind is told from the contents, not the name }
      Img.LoadFromStream(Stream);
      Most := 0;
      glGetIntegerv(GL_MAX_TEXTURE_SIZE, @Most);
      if (Img.Width < 1) or (Img.Height < 1) or (Img.Width > Most) or (Img.Height > Most) then
        Exit(Format('the picture is %dx%d; the most is %d a side', [Img.Width, Img.Height, Most]));
      GetMem(Pixels, PtrUInt(Img.Width) * Img.Height * 4);
      P := Pixels;
      for Y := 0 to Img.Height - 1 do
        for X := 0 to Img.Width - 1 do
        begin
          C := Img.Colors[X, Y];
          P[0] := Over(C.Red, BackRed);
          P[1] := Over(C.Green, BackGreen);
          P[2] := Over(C.Blue, BackBlue);
          P[3] := 255;
          Inc(P, 4);
        end;
      glGenTextures(1, @Tex);
      glBindTexture(GL_TEXTURE_2D, Tex);
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, Img.Width, Img.Height, 0, GL_RGBA, GL_UNSIGNED_BYTE, Pixels);
      { smaller levels, so a picture much larger than the screen does not shimmer }
      glGenerateMipmap(GL_TEXTURE_2D);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
      if FBackTex <> 0 then glDeleteTextures(1, @FBackTex);
      FBackTex := Tex;
      FBackW := Img.Width;
      FBackH := Img.Height;
      FBackPath := Path;
      FBackAge := Age;
      Log(Format('cube picture %s (%dx%d)', [Path, FBackW, FBackH]));
    except
      { a damaged or strange file must not take the compositor down }
      on E: Exception do Result := 'cannot read the picture: ' + E.Message;
    end;
  finally
    FreeMem(Pixels);
    Img.Free;
    Stream.Free;
  end;
end;

{ The picture fills the screen, keeping its shape; what overhangs is cut off }
procedure TRenderer.DrawBackdrop;
var
  K, W, H: Double;
begin
  if FBackTex = 0 then Exit;
  K := Max(FWidth / FBackW, FHeight / FBackH);
  W := FBackW * K;
  H := FBackH * K;
  glUseProgram(FProg);
  glBindVertexArray(FVao);
  glBindTexture(GL_TEXTURE_2D, FBackTex);
  glUniform2f(uScreen, FWidth, FHeight);
  glUniform4f(uRect, (FWidth - W) / 2, (FHeight - H) / 2, W, H);
  glUniform1f(uOpacity, 1);
  glUniform2f(uAnim, 1, 0);
  glUniform1i(uWobbly, 0);
  glUniform1i(uMode, 0);
  glUniform1f(uCorner, 0);
  glUniform1f(uDim, 0);
  glUniform1f(uRim, 0);
  glUniform1i(uFlip, 0);
  glUniform1i(uAlpha, 0);
  FBent := False;
  Quad(nil, 0, 0, Ceil(W), Ceil(H));
end;

procedure TRenderer.PaintCube(Wins: TWinList; From, Steps, Desks: Integer; Progress, Zoom: Double);
var
  I, Count, Way, Sides: Integer;
  Side, Turn, Angle, Apothem, Dist, Eased: Double;
begin
  Count := Abs(Steps) + 1;
  if Steps < 0 then Way := -1 else Way := 1;
  { two workspaces still get a cube's right angle, not a flat flip }
  Sides := Max(Desks, 3);
  if Desks = 2 then Sides := 4;
  Side := 2 * Pi / Sides;
  MakeFaces(Count);
  for I := 0 to Count - 1 do
    DrawScene(Wins, FFaceFbo[I], ((From + Way * I) mod Desks + Desks) mod Desks);

  Eased := Progress * Progress * (3 - 2 * Progress);
  Turn := Abs(Steps) * Side * Eased;
  Apothem := FWidth / (2 * Tan(Side / 2));
  Dist := 2 * FWidth;
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glViewport(0, 0, FWidth, FHeight);
  glDisable(GL_BLEND);
  glDisable(GL_SCISSOR_TEST);
  glClearColor(BackRed, BackGreen, BackBlue, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  DrawBackdrop;
  glUseProgram(FCubeProg);
  glBindVertexArray(FVao);
  glUniform2f(uExtent, FWidth, FHeight);
  glUniform1f(uApothem, Apothem);
  glUniform1f(uDist, Dist);
  glUniform1f(uScale, 1 - Zoom * Sin(Pi * Eased));
  for I := 0 to Count - 1 do
  begin
    Angle := Way * (I * Side - Turn);
    { a convex solid: the sides that face the eye never overlap }
    if Dist * Cos(Angle) - Apothem * (1 - Cos(Angle)) <= 0 then Continue;
    glBindTexture(GL_TEXTURE_2D, FFaceTex[I]);
    glUniform1f(uAngle, Angle);
    glUniform1f(uShade, 0.4 + 0.6 * Max(0, Cos(Angle)));
    glDrawArrays(GL_TRIANGLES, 0, FVerts);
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
  DropFaces;
  SetBackdrop('');
  glXMakeCurrent(FDpy, None, nil);
  glXDestroyContext(FDpy, FCtx);
  XDestroyWindow(FDpy, FOut);
  XCompositeReleaseOverlayWindow(FDpy, FRoot);
  inherited;
end;

end.
