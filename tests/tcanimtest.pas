program tcanimtest;

{ Prints curve values, to compare with an independent calculation }

{$mode objfpc}{$H+}

uses
  SysUtils, tcanim;

var
  I: Integer;
begin
  for I := 0 to 20 do
    WriteLn(Format('%.6f %.6f', [Bezier(0.24, 0.64, 0.79, 0.98, I / 20), Bezier(0.21, 0.02, 0.76, 0.36, I / 20)]));
end.
