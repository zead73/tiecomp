unit tcwins;

{ The root window's children in stacking order, bottom first, kept current
  from SubstructureNotify events. No GL here: the renderer owns the textures
  and is told through OnForget when a window's resources must go. }

{$mode objfpc}{$H+}

interface

uses
  Classes, ctypes, x, xlib, tcxext;

type
  TWin = class
    Id: TWindow;
    X, Y, W, H, Border, Depth: Integer;
    Mapped: Boolean;
    InputOnly: Boolean;
    Damage: TDamage;
    { bounding shape, relative to the window's inner origin }
    Rects: array of TXRectangle;
    Shaped: Boolean;
    ShapeStale: Boolean;
    { renderer state }
    Pix: TPixmap;
    GlxPix: TXID;
    Tex: Cardinal;
    PixW, PixH: Integer;
    PixStale: Boolean;    { needs a new named pixmap }
    TexStale: Boolean;    { damaged since the last bind }
    YInverted, HasAlpha: Boolean;
    { what the window is, read from the client inside it }
    KindStale: Boolean;
    Fades: Boolean;       { subject to the focus opacity settings }
    Opacity: Single;      { set before painting }
    function OuterW: Integer;
    function OuterH: Integer;
  end;

  TWinEvent = procedure(W: TWin) of object;

  TWinList = class
  private
    FDpy: PDisplay;
    FRoot: TWindow;
    FList: TFPList;
    FOnForget: TWinEvent;
    function IndexOf(Id: TWindow): Integer;
    procedure Place(Index: Integer; Above: TWindow);
  public
    constructor Create(Dpy: PDisplay; Root: TWindow; OnForget: TWinEvent);
    procedure Scan;
    function Find(Id: TWindow): TWin;
    function Count: Integer;
    function At(I: Integer): TWin;
    procedure Add(Id: TWindow);
    procedure Remove(Id: TWindow; Destroyed: Boolean);
    procedure MapWin(Id: TWindow);
    procedure UnmapWin(Id: TWindow);
    procedure Configure(var Ev: TXConfigureEvent);
    procedure Circulate(Id: TWindow; ToTop: Boolean);
    procedure RefreshShape(W: TWin);
    procedure RefreshKind(W: TWin);
    procedure KindsStale;
    function TopLevelOf(Id: TWindow): TWindow;
  end;

implementation

function TWin.OuterW: Integer;
begin
  Result := W + 2 * Border;
end;

function TWin.OuterH: Integer;
begin
  Result := H + 2 * Border;
end;

constructor TWinList.Create(Dpy: PDisplay; Root: TWindow; OnForget: TWinEvent);
begin
  FDpy := Dpy;
  FRoot := Root;
  FList := TFPList.Create;
  FOnForget := OnForget;
end;

{ The caller must already be selecting SubstructureNotify on the root }
procedure TWinList.Scan;
var
  R, P: TWindow;
  Kids: PWindow;
  N: cuint;
  I: Integer;
begin
  XGrabServer(FDpy);
  Kids := nil;
  N := 0;
  if XQueryTree(FDpy, FRoot, @R, @P, @Kids, @N) <> 0 then
    for I := 0 to Integer(N) - 1 do Add(Kids[I]);
  if Kids <> nil then XFree(Kids);
  XUngrabServer(FDpy);
end;

function TWinList.Count: Integer;
begin
  Result := FList.Count;
end;

function TWinList.At(I: Integer): TWin;
begin
  Result := TWin(FList[I]);
end;

function TWinList.IndexOf(Id: TWindow): Integer;
var
  I: Integer;
begin
  for I := FList.Count - 1 downto 0 do
    if TWin(FList[I]).Id = Id then Exit(I);
  Result := -1;
end;

function TWinList.Find(Id: TWindow): TWin;
var
  I: Integer;
begin
  I := IndexOf(Id);
  if I < 0 then Result := nil else Result := At(I);
end;

{ New windows go on top; a window already listed is left alone }
procedure TWinList.Add(Id: TWindow);
var
  A: TXWindowAttributes;
  W: TWin;
begin
  if IndexOf(Id) >= 0 then Exit;
  if XGetWindowAttributes(FDpy, Id, @A) = 0 then Exit;
  W := TWin.Create;
  W.Id := Id;
  W.X := A.x; W.Y := A.y; W.W := A.width; W.H := A.height;
  W.Border := A.border_width;
  W.Depth := A.depth;
  W.InputOnly := A.c_class = InputOnly;
  W.Mapped := A.map_state <> IsUnmapped;
  W.PixStale := True;
  W.ShapeStale := True;
  W.KindStale := True;
  W.Opacity := 1;
  if not W.InputOnly then
  begin
    W.Damage := XDamageCreate(FDpy, Id, XDamageReportNonEmpty);
    XShapeSelectInput(FDpy, Id, ShapeNotifyMask);
  end;
  FList.Add(W);
end;

procedure TWinList.Remove(Id: TWindow; Destroyed: Boolean);
var
  I: Integer;
  W: TWin;
begin
  I := IndexOf(Id);
  if I < 0 then Exit;
  W := At(I);
  FList.Delete(I);
  FOnForget(W);
  { the server frees a destroyed window's damage object itself }
  if (W.Damage <> 0) and not Destroyed then
  begin
    XDamageDestroy(FDpy, W.Damage);
    XShapeSelectInput(FDpy, W.Id, 0);
  end;
  W.Free;
end;

procedure TWinList.MapWin(Id: TWindow);
var
  W: TWin;
begin
  W := Find(Id);
  if W = nil then Exit;
  W.Mapped := True;
  W.PixStale := True;     { every map gets a new backing pixmap }
  W.KindStale := True;
end;

{ The last pixmap is kept: close and minimize animations will draw it }
procedure TWinList.UnmapWin(Id: TWindow);
var
  W: TWin;
begin
  W := Find(Id);
  if W <> nil then W.Mapped := False;
end;

{ Moves the entry at Index directly above the sibling (None = to the bottom) }
procedure TWinList.Place(Index: Integer; Above: TWindow);
var
  W: Pointer;
  A: Integer;
begin
  W := FList[Index];
  FList.Delete(Index);
  if Above = None then FList.Insert(0, W)
  else
  begin
    A := IndexOf(Above);
    if A < 0 then FList.Insert(Index, W)    { unknown sibling: stay put }
    else FList.Insert(A + 1, W);
  end;
end;

procedure TWinList.Configure(var Ev: TXConfigureEvent);
var
  I: Integer;
  W: TWin;
begin
  I := IndexOf(Ev.window);
  if I < 0 then Exit;
  W := At(I);
  if (W.W <> Ev.width) or (W.H <> Ev.height) or (W.Border <> Ev.border_width) then
  begin
    W.PixStale := True;
    W.ShapeStale := True;
  end;
  W.X := Ev.x; W.Y := Ev.y; W.W := Ev.width; W.H := Ev.height;
  W.Border := Ev.border_width;
  Place(I, Ev.above);
end;

procedure TWinList.Circulate(Id: TWindow; ToTop: Boolean);
var
  I: Integer;
  W: Pointer;
begin
  I := IndexOf(Id);
  if I < 0 then Exit;
  W := FList[I];
  FList.Delete(I);
  if ToTop then FList.Add(W) else FList.Insert(0, W);
end;

{ Ask whether the window is shaped at all: the rectangles of an unshaped one
  cannot be used to tell, because the server reports a bordered window's as
  one border width short on the right and bottom. }
procedure TWinList.RefreshShape(W: TWin);
var
  R: PXRectangle;
  N, Order, I, XB, YB, XC, YC: cint;
  WB, HB, WC, HC: cuint;
  BoundingShaped, ClipShaped: TBool;
begin
  W.ShapeStale := False;
  W.Shaped := False;
  SetLength(W.Rects, 0);
  BoundingShaped := 0;
  if XShapeQueryExtents(FDpy, W.Id, @BoundingShaped, @XB, @YB, @WB, @HB,
      @ClipShaped, @XC, @YC, @WC, @HC) = 0 then Exit;
  if BoundingShaped = 0 then Exit;
  W.Shaped := True;
  N := 0;
  R := XShapeGetRectangles(FDpy, W.Id, ShapeBounding, @N, @Order);
  SetLength(W.Rects, N);
  for I := 0 to N - 1 do W.Rects[I] := R[I];
  if R <> nil then XFree(R);
end;

procedure TWinList.KindsStale;
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do At(I).KindStale := True;
end;

{ The window manager wraps clients in frames. The client is the descendant
  carrying WM_STATE; without one (override-redirect, no WM) it is the window
  itself. Which types fade follows what picom does with no wintypes options:
  normal, utility and untyped windows only. }
procedure TWinList.RefreshKind(W: TWin);
var
  StateAtom, TypeAtom: TAtom;
  Client: TWindow;

  function FirstValue(Id: TWindow; Prop: TAtom; out Value: culong): Boolean;
  var
    AType: TAtom;
    AFormat: cint;
    N, After: culong;
    Data: PByte;
  begin
    Result := False;
    Value := 0;
    Data := nil;
    if (XGetWindowProperty(FDpy, Id, Prop, 0, 1, False, AnyPropertyType, @AType, @AFormat, @N, @After,
        @Data) = Success) and (Data <> nil) then
    begin
      if (AFormat = 32) and (N >= 1) then
      begin
        Value := PCULong(Data)^;
        Result := True;
      end;
      XFree(Data);
    end;
  end;

  function Search(Id: TWindow; Depth: Integer): TWindow;
  var
    R, P: TWindow;
    Kids: PWindow;
    N: cuint;
    I: Integer;
    V: culong;
  begin
    if FirstValue(Id, StateAtom, V) then Exit(Id);
    Result := None;
    if Depth = 0 then Exit;
    Kids := nil;
    N := 0;
    if XQueryTree(FDpy, Id, @R, @P, @Kids, @N) = 0 then Exit;
    for I := Integer(N) - 1 downto 0 do
    begin
      Result := Search(Kids[I], Depth - 1);
      if Result <> None then Break;
    end;
    if Kids <> nil then XFree(Kids);
  end;

  { The first type in the list that we know, so a toolkit's private ones are
    skipped; '' if there is none. }
  function KnownType(Id: TWindow): string;
  const
    Known: array[0..13] of string = ('NORMAL', 'UTILITY', 'DESKTOP', 'DOCK', 'TOOLBAR', 'MENU', 'SPLASH',
      'DIALOG', 'DROPDOWN_MENU', 'POPUP_MENU', 'TOOLTIP', 'NOTIFICATION', 'COMBO', 'DND');
  var
    AType: TAtom;
    AFormat: cint;
    N, After: culong;
    Data: PByte;
    I, K: Integer;
  begin
    Result := '';
    Data := nil;
    if (XGetWindowProperty(FDpy, Id, TypeAtom, 0, 16, False, AnyPropertyType, @AType, @AFormat, @N, @After,
        @Data) <> Success) or (Data = nil) then Exit;
    if AFormat = 32 then
      for I := 0 to Integer(N) - 1 do
      begin
        for K := 0 to High(Known) do
          if PCULong(Data)[I] = XInternAtom(FDpy, PChar('_NET_WM_WINDOW_TYPE_' + Known[K]), False) then
          begin
            Result := Known[K];
            Break;
          end;
        if Result <> '' then Break;
      end;
    XFree(Data);
  end;

  { an untyped, managed transient counts as a dialog }
  function IsTransient(Id: TWindow): Boolean;
  var
    A: TXWindowAttributes;
    Parent: culong;
  begin
    Result := (XGetWindowAttributes(FDpy, Id, @A) <> 0) and (A.override_redirect = 0)
      and FirstValue(Id, XInternAtom(FDpy, 'WM_TRANSIENT_FOR', False), Parent);
  end;

var
  Kind: string;
begin
  W.KindStale := False;
  StateAtom := XInternAtom(FDpy, 'WM_STATE', False);
  TypeAtom := XInternAtom(FDpy, '_NET_WM_WINDOW_TYPE', False);
  Client := Search(W.Id, 3);
  if Client = None then Client := W.Id;
  Kind := KnownType(Client);
  if Kind = '' then W.Fades := not IsTransient(Client)
  else W.Fades := (Kind = 'NORMAL') or (Kind = 'UTILITY');
end;

{ The root child that contains this window, or None }
function TWinList.TopLevelOf(Id: TWindow): TWindow;
var
  R, P: TWindow;
  Kids: PWindow;
  N: cuint;
  Steps: Integer;
begin
  for Steps := 1 to 8 do
  begin
    Kids := nil;
    if (Id = None) or (XQueryTree(FDpy, Id, @R, @P, @Kids, @N) = 0) then Break;
    if Kids <> nil then XFree(Kids);
    if P = R then Exit(Id);
    Id := P;
  end;
  Result := None;
end;

end.
