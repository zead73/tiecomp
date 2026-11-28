program tcclient;

{ Test window for the spike. Quadrants: red, green / blue, white.
  SIGUSR1 turns the top left quadrant yellow (live update),
  SIGUSR2 resizes to 400x240. Prints its window id. }

{$mode objfpc}{$H+}

uses
  ctypes, SysUtils, BaseUnix, x, xlib;

var
  Dpy: PDisplay;
  Win: TWindow;
  GC: TGC;
  W: Integer = 300;
  H: Integer = 200;
  First: culong = $FF0000;
  Redraw: Boolean = False;
  Grow: Boolean = False;

procedure OnSignal(Sig: cint); cdecl;
begin
  if Sig = SIGUSR1 then begin First := $FFFF00; Redraw := True; end
  else Grow := True;
end;

procedure Fill(Color: culong; X, Y: Integer);
begin
  XSetForeground(Dpy, GC, Color);
  XFillRectangle(Dpy, Win, GC, X, Y, W div 2, H div 2);
end;

procedure Paint;
begin
  Fill(First, 0, 0);
  Fill($00FF00, W div 2, 0);
  Fill($0000FF, 0, H div 2);
  Fill($FFFFFF, W div 2, H div 2);
  XFlush(Dpy);
end;

var
  Ev: TXEvent;
begin
  Dpy := XOpenDisplay(nil);
  if Dpy = nil then Halt(1);
  Win := XCreateSimpleWindow(Dpy, DefaultRootWindow(Dpy), 20, 20, W, H, 0, 0, 0);
  XStoreName(Dpy, Win, 'tcclient');
  XSelectInput(Dpy, Win, ExposureMask);
  GC := XCreateGC(Dpy, Win, 0, nil);
  FpSignal(SIGUSR1, @OnSignal);
  FpSignal(SIGUSR2, @OnSignal);
  XMapWindow(Dpy, Win);
  XFlush(Dpy);
  WriteLn('0x', HexStr(Win, 8));
  Flush(Output);
  while True do
  begin
    while XPending(Dpy) > 0 do
    begin
      XNextEvent(Dpy, @Ev);
      if Ev._type = Expose then Redraw := True;
    end;
    if Grow then
    begin
      Grow := False;
      W := 400; H := 240;
      XResizeWindow(Dpy, Win, W, H);
      Redraw := True;
    end;
    if Redraw then begin Redraw := False; Paint; end;
    Sleep(20);
  end;
end.
