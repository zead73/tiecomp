unit tcwobble;

{ Wobbly windows. A 4 x 4 grid of points covers the window; each has an offset
  from where it belongs. Moving the window leaves the points where they were on
  screen, except the one the pointer holds; springs (to home and to the
  neighbours) then pull them back. The renderer bends the window through them. }

{$mode objfpc}{$H+}

interface

const
  Nodes = 4;
  Tick = 4;              { ms per physics step, whatever the frame rate }

type
  TNode = record
    X, Y, VX, VY: Double;
  end;

  TWobble = record
    Active: Boolean;     { bent or still moving }
    Held: Boolean;       { a drag is in progress }
    PinI, PinJ: Integer; { the point under the pointer }
    Node: array[0..Nodes - 1, 0..Nodes - 1] of TNode;   { [column, row] }
    Last: QWord;         { when the physics last ran }
    Spare: Double;       { ms not yet simulated }
    Age: Integer;        { ms simulated since the release }
  end;

procedure WobbleReset(var W: TWobble);
{ GrabU and GrabV say where the window is held, 0..1 across and down }
procedure WobbleGrab(var W: TWobble; GrabU, GrabV: Double);
{ The window moved by DX, DY: the free points stay behind }
procedure WobbleMove(var W: TWobble; DX, DY: Double; Now: QWord);
procedure WobbleRelease(var W: TWobble);
{ Runs the springs for so many milliseconds; True once it has come to rest }
function WobbleRun(var W: TWobble; Millis, Stiffness, Friction: Double): Boolean;

implementation

uses
  Math;

const
  MaxOffset = 250;       { pixels: a flick arrives as one big jump }
  RestOffset = 0.4;
  RestSpeed = 6;         { pixels per second }

procedure WobbleReset(var W: TWobble);
begin
  FillChar(W, SizeOf(W), 0);
end;

procedure WobbleGrab(var W: TWobble; GrabU, GrabV: Double);
begin
  W.Held := True;
  W.PinI := EnsureRange(Round(GrabU * (Nodes - 1)), 0, Nodes - 1);
  W.PinJ := EnsureRange(Round(GrabV * (Nodes - 1)), 0, Nodes - 1);
  W.Age := 0;
end;

procedure WobbleMove(var W: TWobble; DX, DY: Double; Now: QWord);
var
  I, J: Integer;
begin
  if not W.Active then
  begin
    W.Active := True;
    W.Last := Now;
    W.Spare := 0;
  end;
  for I := 0 to Nodes - 1 do
    for J := 0 to Nodes - 1 do
      with W.Node[I, J] do
        if W.Held and (I = W.PinI) and (J = W.PinJ) then
        begin
          X := 0; Y := 0; VX := 0; VY := 0;
        end
        else
        begin
          X := EnsureRange(X - DX, -MaxOffset, MaxOffset);
          Y := EnsureRange(Y - DY, -MaxOffset, MaxOffset);
        end;
end;

procedure WobbleRelease(var W: TWobble);
begin
  W.Held := False;
  W.Age := 0;
end;

procedure Step(var W: TWobble; Stiffness, Friction: Double);
const
  DT = Tick / 1000;
var
  Old: array[0..Nodes - 1, 0..Nodes - 1] of TNode;
  I, J: Integer;
  AX, AY: Double;

  procedure Pull(NI, NJ: Integer);
  begin
    if (NI < 0) or (NI >= Nodes) or (NJ < 0) or (NJ >= Nodes) then Exit;
    AX := AX + Stiffness * (Old[NI, NJ].X - Old[I, J].X);
    AY := AY + Stiffness * (Old[NI, NJ].Y - Old[I, J].Y);
  end;

begin
  Old := W.Node;
  for I := 0 to Nodes - 1 do
    for J := 0 to Nodes - 1 do
    begin
      if W.Held and (I = W.PinI) and (J = W.PinJ) then Continue;
      AX := -Stiffness * Old[I, J].X - Friction * Old[I, J].VX;
      AY := -Stiffness * Old[I, J].Y - Friction * Old[I, J].VY;
      Pull(I - 1, J); Pull(I + 1, J); Pull(I, J - 1); Pull(I, J + 1);
      with W.Node[I, J] do
      begin
        VX := VX + AX * DT;
        VY := VY + AY * DT;
        X := EnsureRange(X + VX * DT, -MaxOffset, MaxOffset);
        Y := EnsureRange(Y + VY * DT, -MaxOffset, MaxOffset);
      end;
    end;
end;

function Still(const W: TWobble): Boolean;
var
  I, J: Integer;
begin
  for I := 0 to Nodes - 1 do
    for J := 0 to Nodes - 1 do
      with W.Node[I, J] do
        if (Abs(X) > RestOffset) or (Abs(Y) > RestOffset) or (Abs(VX) > RestSpeed) or (Abs(VY) > RestSpeed) then
          Exit(False);
  Result := True;
end;

function WobbleRun(var W: TWobble; Millis, Stiffness, Friction: Double): Boolean;
var
  Held: Boolean;
begin
  Result := False;
  if not W.Active then Exit;
  W.Spare := W.Spare + Millis;
  while W.Spare >= Tick do
  begin
    W.Spare := W.Spare - Tick;
    Step(W, Stiffness, Friction);
    Inc(W.Age, Tick);
    if Still(W) then
    begin
      { flat again; a drag that pauses may start it once more }
      Held := W.Held;
      FillChar(W.Node, SizeOf(W.Node), 0);
      W.Active := False;
      W.Held := Held;
      Exit(True);
    end;
  end;
end;

end.
