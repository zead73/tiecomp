unit tcrules;

{ Per-window rules, in rules.conf beside the config file. The settings file is
  rewritten by "save", so rules live apart and are only ever read. Lines:

    opacity class NAME 0.85
    shadow  off class NAME
    blur    off type desktop
    corners off class NAME

  "class" is the second part of WM_CLASS, matched exactly; "type" is the end of
  a _NET_WM_WINDOW_TYPE name, in any case. }

{$mode objfpc}{$H+}

interface

type
  TWindowStyle = record
    Opacity: Double;        { -1: no rule }
    Shadow, Blur, Corners: Boolean;
  end;

function RulesPath: string;
procedure LoadRules;
{ ClassName is WM_CLASS's second part; Kind the window type's last word, or '' }
function StyleFor(const ClassName, Kind: string): TWindowStyle;

implementation

uses
  Classes, SysUtils, tcconf, tclog;

type
  TWhat = (wOpacity, wShadow, wBlur, wCorners);

  TRule = record
    What: TWhat;
    ByType: Boolean;
    Name: string;
    Value: Double;
  end;

var
  Rules: array of TRule;

function RulesPath: string;
begin
  Result := GetEnvironmentVariable('TIECOMP_RULES');
  if Result = '' then Result := ExtractFilePath(ConfigPath) + 'rules.conf';
end;

procedure Add(What: TWhat; ByType: Boolean; const Name: string; Value: Double);
begin
  SetLength(Rules, Length(Rules) + 1);
  Rules[High(Rules)].What := What;
  Rules[High(Rules)].ByType := ByType;
  Rules[High(Rules)].Name := Name;
  Rules[High(Rules)].Value := Value;
end;

procedure LoadRules;
var
  Lines, W: TStringList;
  I: Integer;
  S: string;
  V: Double;
  Dot: TFormatSettings;
  What: TWhat;
  Good: Boolean;
begin
  SetLength(Rules, 0);
  if not FileExists(RulesPath) then Exit;
  Dot := DefaultFormatSettings;
  Dot.DecimalSeparator := '.';
  Lines := TStringList.Create;
  W := TStringList.Create;
  try
    try
      Lines.LoadFromFile(RulesPath);
      for I := 0 to Lines.Count - 1 do
      begin
        S := Trim(Lines[I]);
        if (S = '') or (S[1] = '#') then Continue;
        W.Clear;
        ExtractStrings([' ', #9], [], PChar(S), W);
        Good := False;
        if (W.Count = 4) and (W[0] = 'opacity') and ((W[1] = 'class') or (W[1] = 'type'))
          and TryStrToFloat(W[3], V, Dot) and (V >= 0) and (V <= 1) then
        begin
          Add(wOpacity, W[1] = 'type', W[2], V);
          Good := True;
        end
        else if (W.Count = 4) and (W[1] = 'off') and ((W[2] = 'class') or (W[2] = 'type')) then
        begin
          Good := True;
          if W[0] = 'shadow' then What := wShadow
          else if W[0] = 'blur' then What := wBlur
          else if W[0] = 'corners' then What := wCorners
          else Good := False;
          if Good then Add(What, W[2] = 'type', W[3], 0);
        end;
        if not Good then Log(Format('%s line %d: not understood', [RulesPath, I + 1]));
      end;
    except
      on E: Exception do Log('cannot read ' + RulesPath + ': ' + E.Message);
    end;
  finally
    W.Free;
    Lines.Free;
  end;
end;

function StyleFor(const ClassName, Kind: string): TWindowStyle;
var
  I: Integer;
  Hit: Boolean;
begin
  Result.Opacity := -1;
  { as picom does without wintypes options: no shadow under the desktop }
  Result.Shadow := Kind <> 'DESKTOP';
  Result.Blur := True;
  Result.Corners := True;
  for I := 0 to High(Rules) do
    with Rules[I] do
    begin
      if ByType then Hit := SameText(Name, Kind) else Hit := Name = ClassName;
      if not Hit then Continue;
      case What of
        { the first opacity rule that matches wins, as in picom }
        wOpacity: if Result.Opacity < 0 then Result.Opacity := Value;
        wShadow: Result.Shadow := False;
        wBlur: Result.Blur := False;
        wCorners: Result.Corners := False;
      end;
    end;
end;

end.
