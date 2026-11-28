program tcanimtest;

{ Prints curve values, to compare with an independent calculation }

{$mode objfpc}{$H+}

uses
  SysUtils, tcanim;

var
  I: Integer;
  A: TAnim;
begin
  if ParamStr(1) = 'clock' then
  begin
    { progress a tick before the start, at it, half way and long after }
    StartAnim(A, akClose, Rest, True, 1000, 0.2, 0.9, 100);
    WriteLn(Format('%.2f %.2f %.2f %.2f', [AnimProgress(A, 999), AnimProgress(A, 1000),
      AnimProgress(A, 1100), AnimProgress(A, 5000)]));
    Halt(0);
  end;
  for I := 0 to 20 do
    WriteLn(Format('%.6f %.6f', [Bezier(0.24, 0.64, 0.79, 0.98, I / 20), Bezier(0.21, 0.02, 0.76, 0.36, I / 20)]));
end.
