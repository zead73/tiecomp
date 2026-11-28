unit tcxext;

{ Hand-written bindings: the parts of XComposite, XDamage, XShape, XFixes and
  GLX_EXT_texture_from_pixmap that tiecomp uses. }

{$mode objfpc}{$H+}

interface

uses
  ctypes, x, xlib, glx;

const
  CompositeRedirectManual = 1;

  XDamageReportNonEmpty = 3;
  XDamageNotify = 0;      { add the extension's event base }

  ShapeBounding = 0;
  ShapeInput = 2;
  ShapeNotifyMask = 1;
  ShapeNotify = 0;        { add the extension's event base }

  GLX_BIND_TO_TEXTURE_RGB_EXT     = $20D0;
  GLX_BIND_TO_TEXTURE_RGBA_EXT    = $20D1;
  GLX_BIND_TO_TEXTURE_TARGETS_EXT = $20D3;
  GLX_Y_INVERTED_EXT              = $20D4;
  GLX_TEXTURE_FORMAT_EXT          = $20D5;
  GLX_TEXTURE_TARGET_EXT          = $20D6;
  GLX_TEXTURE_FORMAT_RGB_EXT      = $20D9;
  GLX_TEXTURE_FORMAT_RGBA_EXT     = $20DA;
  GLX_TEXTURE_2D_BIT_EXT          = $0002;
  GLX_TEXTURE_2D_EXT              = $20DC;
  GLX_FRONT_LEFT_EXT              = $20DE;

type
  TDamage = TXID;
  TXserverRegion = TXID;

  PXDamageNotifyEvent = ^TXDamageNotifyEvent;
  TXDamageNotifyEvent = record
    _type: cint;
    serial: culong;
    send_event: TBool;
    display: PDisplay;
    drawable: TDrawable;
    damage: TDamage;
    level: cint;
    more: TBool;
    timestamp: TTime;
    area: TXRectangle;
    geometry: TXRectangle;
  end;

  PXShapeEvent = ^TXShapeEvent;
  TXShapeEvent = record
    _type: cint;
    serial: culong;
    send_event: TBool;
    display: PDisplay;
    window: TWindow;
    kind: cint;
    x, y: cint;
    width, height: cuint;
    time: TTime;
    shaped: TBool;
  end;

  TglXBindTexImageEXT = procedure(dpy: PDisplay; drawable: TXID; buffer: cint; attribs: pcint); cdecl;
  TglXReleaseTexImageEXT = procedure(dpy: PDisplay; drawable: TXID; buffer: cint); cdecl;
  TglXSwapIntervalEXT = procedure(dpy: PDisplay; drawable: TXID; interval: cint); cdecl;

function XCompositeQueryExtension(dpy: PDisplay; EventBase, ErrorBase: pcint): TBool; cdecl; external 'Xcomposite';
function XCompositeQueryVersion(dpy: PDisplay; Major, Minor: pcint): TStatus; cdecl; external 'Xcomposite';
procedure XCompositeRedirectSubwindows(dpy: PDisplay; w: TWindow; update: cint); cdecl; external 'Xcomposite';
procedure XCompositeUnredirectSubwindows(dpy: PDisplay; w: TWindow; update: cint); cdecl; external 'Xcomposite';
function XCompositeNameWindowPixmap(dpy: PDisplay; w: TWindow): TPixmap; cdecl; external 'Xcomposite';
function XCompositeGetOverlayWindow(dpy: PDisplay; w: TWindow): TWindow; cdecl; external 'Xcomposite';
procedure XCompositeReleaseOverlayWindow(dpy: PDisplay; w: TWindow); cdecl; external 'Xcomposite';

function XDamageQueryExtension(dpy: PDisplay; EventBase, ErrorBase: pcint): TBool; cdecl; external 'Xdamage';
function XDamageCreate(dpy: PDisplay; drawable: TDrawable; level: cint): TDamage; cdecl; external 'Xdamage';
procedure XDamageDestroy(dpy: PDisplay; damage: TDamage); cdecl; external 'Xdamage';
procedure XDamageSubtract(dpy: PDisplay; damage: TDamage; repair, parts: TXID); cdecl; external 'Xdamage';

function XShapeQueryExtension(dpy: PDisplay; EventBase, ErrorBase: pcint): TBool; cdecl; external 'Xext';
procedure XShapeSelectInput(dpy: PDisplay; w: TWindow; mask: culong); cdecl; external 'Xext';
function XShapeQueryExtents(dpy: PDisplay; w: TWindow; bShaped: PBool; xb, yb: pcint; wb, hb: pcuint;
  cShaped: PBool; xc, yc: pcint; wc, hc: pcuint): TStatus; cdecl; external 'Xext';
function XShapeGetRectangles(dpy: PDisplay; w: TWindow; kind: cint; count, ordering: pcint): PXRectangle; cdecl;
  external 'Xext';

function XFixesQueryVersion(dpy: PDisplay; Major, Minor: pcint): TStatus; cdecl; external 'Xfixes';
function XFixesCreateRegion(dpy: PDisplay; rects: PXRectangle; n: cint): TXserverRegion; cdecl; external 'Xfixes';
procedure XFixesSetWindowShapeRegion(dpy: PDisplay; w: TWindow; kind, xoff, yoff: cint; region: TXserverRegion);
  cdecl; external 'Xfixes';
procedure XFixesDestroyRegion(dpy: PDisplay; region: TXserverRegion); cdecl; external 'Xfixes';

var
  glXBindTexImageEXT: TglXBindTexImageEXT;
  glXReleaseTexImageEXT: TglXReleaseTexImageEXT;
  glXSwapIntervalEXT: TglXSwapIntervalEXT;     { nil if unsupported }

{ False if the screen lacks texture_from_pixmap }
function LoadGlxExtensions(dpy: PDisplay; screen: cint): Boolean;

implementation

function LoadGlxExtensions(dpy: PDisplay; screen: cint): Boolean;
var
  Exts: AnsiString;

  function Has(const Name: AnsiString): Boolean;
  begin
    Result := Pos(' ' + Name + ' ', Exts) > 0;
  end;

begin
  Exts := ' ' + AnsiString(glXQueryExtensionsString(dpy, screen)) + ' ';
  if not Has('GLX_EXT_texture_from_pixmap') then Exit(False);
  Pointer(glXBindTexImageEXT) := glXGetProcAddress('glXBindTexImageEXT');
  Pointer(glXReleaseTexImageEXT) := glXGetProcAddress('glXReleaseTexImageEXT');
  if Has('GLX_EXT_swap_control') then
    Pointer(glXSwapIntervalEXT) := glXGetProcAddress('glXSwapIntervalEXT');
  Result := Assigned(glXBindTexImageEXT) and Assigned(glXReleaseTexImageEXT);
end;

end.
