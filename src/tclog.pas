unit tclog;

{ Messages go to stderr; TIECOMP_DEBUG=1 adds the chatty ones. }

{$mode objfpc}{$H+}

interface

procedure Log(const Msg: string);
procedure Debug(const Msg: string);
procedure Die(const Msg: string);

implementation

uses
  SysUtils;

var
  Verbose: Boolean;

procedure Log(const Msg: string);
begin
  WriteLn(StdErr, 'tiecomp: ', Msg);
  Flush(StdErr);
end;

procedure Debug(const Msg: string);
begin
  if Verbose then Log(Msg);
end;

procedure Die(const Msg: string);
begin
  Log(Msg);
  Halt(1);
end;

initialization
  Verbose := GetEnvironmentVariable('TIECOMP_DEBUG') <> '';
end.
