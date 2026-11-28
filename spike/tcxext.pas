unit tcxext;

{ Hand-written bindings FPC 3.2.2 does not ship: the parts of XComposite,
  XDamage and GLX_EXT_texture_from_pixmap that tiecomp uses. }

{$mode objfpc}{$H+}

interface

uses
  ctypes, x, xlib, glx;

const
  CompositeRedirectAutomatic = 0;
  CompositeRedirectManual = 1;

  XDamageReportNonEmpty = 3;
  XDamageNotify = 0;   { add the extension's event base }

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

  TglXBindTexImageEXT = procedure(dpy: PDisplay; drawable: TXID; buffer: cint; attribs: pcint); cdecl;
  TglXReleaseTexImageEXT = procedure(dpy: PDisplay; drawable: TXID; buffer: cint); cdecl;

function XCompositeQueryExtension(dpy: PDisplay; EventBase, ErrorBase: pcint): TBool; cdecl;
  external 'Xcomposite';
function XCompositeQueryVersion(dpy: PDisplay; Major, Minor: pcint): TStatus; cdecl;
  external 'Xcomposite';
procedure XCompositeRedirectWindow(dpy: PDisplay; w: TWindow; update: cint); cdecl;
  external 'Xcomposite';
function XCompositeNameWindowPixmap(dpy: PDisplay; w: TWindow): TPixmap; cdecl;
  external 'Xcomposite';

function XDamageQueryExtension(dpy: PDisplay; EventBase, ErrorBase: pcint): TBool; cdecl;
  external 'Xdamage';
function XDamageCreate(dpy: PDisplay; drawable: TDrawable; level: cint): TDamage; cdecl;
  external 'Xdamage';
procedure XDamageDestroy(dpy: PDisplay; damage: TDamage); cdecl; external 'Xdamage';
procedure XDamageSubtract(dpy: PDisplay; damage: TDamage; repair, parts: TXID); cdecl;
  external 'Xdamage';

var
  glXBindTexImageEXT: TglXBindTexImageEXT;
  glXReleaseTexImageEXT: TglXReleaseTexImageEXT;

{ False if the screen lacks texture_from_pixmap }
function LoadTexFromPixmap(dpy: PDisplay; screen: cint): Boolean;

implementation

function LoadTexFromPixmap(dpy: PDisplay; screen: cint): Boolean;
var
  Exts: AnsiString;
begin
  Exts := ' ' + AnsiString(glXQueryExtensionsString(dpy, screen)) + ' ';
  if Pos(' GLX_EXT_texture_from_pixmap ', Exts) = 0 then Exit(False);
  Pointer(glXBindTexImageEXT) := glXGetProcAddress('glXBindTexImageEXT');
  Pointer(glXReleaseTexImageEXT) := glXGetProcAddress('glXReleaseTexImageEXT');
  Result := Assigned(glXBindTexImageEXT) and Assigned(glXReleaseTexImageEXT);
end;

end.
