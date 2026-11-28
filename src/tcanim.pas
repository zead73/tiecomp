unit tcanim;

{ Window animations, after picom 13's presets (data/animation_presets.conf):

    appear     opacity 0 to 1 linearly, scale S to 1, centred
    disappear  opacity to 0 linearly, scale 1 to S, centred
    slide-in   from one window height above, clipped to the window's rectangle
    slide-out  one window height downwards, clipped, opacity unchanged

  An animation runs from the values it has now, so a new one can interrupt an
  old one without a jump. }

{$mode objfpc}{$H+}

interface

type
  TAnimKind = (akNone, akOpen, akClose, akShow, akHide);

  TAnimValues = record
    Alpha, Scale, Dy: Double;
  end;

  TAnim = record
    Kind: TAnimKind;
    Start: QWord;
    Length: Double;          { milliseconds }
    From, Goal: TAnimValues;
    Frames: Integer;         { painted so far, for the log }
  end;

const
  AnimNames: array[TAnimKind] of string = ('none', 'open', 'close', 'show', 'hide');
  Rest: TAnimValues = (Alpha: 1; Scale: 1; Dy: 0);

{ CSS-style curve through (0,0), (X1,Y1), (X2,Y2), (1,1): y where x = U }
function Bezier(X1, Y1, X2, Y2, U: Double): Double;
{ Current is where the window is drawn now; Fresh if nothing was animating }
procedure StartAnim(var A: TAnim; Kind: TAnimKind; const Current: TAnimValues; Fresh: Boolean;
  Now: QWord; Seconds, Scale: Double; Height: Integer);
function AnimProgress(const A: TAnim; Now: QWord): Double;
function AnimAt(const A: TAnim; P: Double): TAnimValues;

implementation

function Bezier(X1, Y1, X2, Y2, U: Double): Double;

  function Axis(P1, P2, T: Double): Double;
  begin
    Result := 3 * Sqr(1 - T) * T * P1 + 3 * (1 - T) * Sqr(T) * P2 + Sqr(T) * T;
  end;

var
  Lo, Hi, T: Double;
  I: Integer;
begin
  if U <= 0 then Exit(0);
  if U >= 1 then Exit(1);
  Lo := 0;
  Hi := 1;
  { x(t) never decreases for control points in 0..1, so halving finds it }
  for I := 1 to 30 do
  begin
    T := (Lo + Hi) / 2;
    if Axis(X1, X2, T) < U then Lo := T else Hi := T;
  end;
  Result := Axis(Y1, Y2, (Lo + Hi) / 2);
end;

procedure StartAnim(var A: TAnim; Kind: TAnimKind; const Current: TAnimValues; Fresh: Boolean;
  Now: QWord; Seconds, Scale: Double; Height: Integer);
begin
  A.Kind := Kind;
  A.Start := Now;
  A.Length := Seconds * 1000;
  A.Frames := 0;
  A.From := Current;
  A.Goal := Rest;
  case Kind of
    akOpen:
      if Fresh then
      begin
        A.From.Alpha := 0;
        A.From.Scale := Scale;
      end;
    akClose:
      begin
        A.Goal.Alpha := 0;
        A.Goal.Scale := Scale;
        A.Goal.Dy := Current.Dy;
      end;
    akShow:
      if Fresh then A.From.Dy := -Height;
    akHide:
      begin
        A.Goal := Current;
        A.Goal.Dy := Height;
      end;
  end;
end;

function AnimProgress(const A: TAnim; Now: QWord): Double;
begin
  if A.Length <= 0 then Exit(1);
  { the caller's clock may have been read just before the animation started,
    and these are unsigned: without this it would count as long finished }
  if Now <= A.Start then Exit(0);
  Result := (Now - A.Start) / A.Length;
  if Result > 1 then Result := 1;
end;

function AnimAt(const A: TAnim; P: Double): TAnimValues;
var
  E: Double;
begin
  if A.Kind in [akOpen, akShow] then E := Bezier(0.24, 0.64, 0.79, 0.98, P)
  else E := Bezier(0.21, 0.02, 0.76, 0.36, P);
  Result.Alpha := A.From.Alpha + (A.Goal.Alpha - A.From.Alpha) * P;
  Result.Scale := A.From.Scale + (A.Goal.Scale - A.From.Scale) * E;
  Result.Dy := A.From.Dy + (A.Goal.Dy - A.From.Dy) * E;
end;

end.
