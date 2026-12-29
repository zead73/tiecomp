unit tcconf;

{ The settings table. One entry drives the config file, the control socket and
  the panel's sliders, so a new effect only has to add a line here. }

{$mode objfpc}{$H+}

interface

type
  TSettingId = (siActiveOpacity, siInactiveOpacity, siFadeTime, siOpenTime, siOpenScale, siCloseTime,
    siCloseScale, siShowTime, siHideTime, siWobble, siStiffness, siFriction,
    siDim, siCorner, siShadowRadius, siShadowOpacity, siShadowX, siShadowY, siBlur,
    siCubeTime, siCubeZoom);

  TSetting = record
    Name: string;
    Min, Max, Step, Default: Double;
    Descr: string;
  end;

const
  Settings: array[TSettingId] of TSetting = (
    (Name: 'active_opacity';   Min: 0.1; Max: 1; Step: 0.01; Default: 1; Descr: 'Focused window opacity'),
    (Name: 'inactive_opacity'; Min: 0.1; Max: 1; Step: 0.01; Default: 1; Descr: 'Unfocused window opacity'),
    { times are in seconds, 0 turns the effect off; the defaults are picom-like }
    (Name: 'fade_time';   Min: 0; Max: 3; Step: 0.01; Default: 0.33; Descr: 'Opacity fade time (s)'),
    (Name: 'open_time';   Min: 0; Max: 3; Step: 0.01; Default: 0.2;  Descr: 'Open animation time (s)'),
    (Name: 'open_scale';  Min: 0.5; Max: 1; Step: 0.01; Default: 0.9; Descr: 'Open: starting size'),
    (Name: 'close_time';  Min: 0; Max: 3; Step: 0.01; Default: 0.2;  Descr: 'Close animation time (s)'),
    (Name: 'close_scale'; Min: 0.5; Max: 1; Step: 0.01; Default: 0.9; Descr: 'Close: final size'),
    (Name: 'show_time';   Min: 0; Max: 3; Step: 0.01; Default: 0.25; Descr: 'Restore slide time (s)'),
    (Name: 'hide_time';   Min: 0; Max: 3; Step: 0.01; Default: 0.25; Descr: 'Minimize slide time (s)'),
    (Name: 'wobble';           Min: 0;  Max: 1;   Step: 0.05; Default: 1;   Descr: 'Wobbly windows: amount'),
    (Name: 'wobble_stiffness'; Min: 20; Max: 400; Step: 5;    Default: 120; Descr: 'Wobble stiffness'),
    (Name: 'wobble_friction';  Min: 2;  Max: 30;  Step: 0.5;  Default: 8;   Descr: 'Wobble friction'),
    (Name: 'inactive_dim';    Min: 0;   Max: 0.9; Step: 0.01; Default: 0.15; Descr: 'Dim unfocused windows'),
    (Name: 'corner_radius';   Min: 0;   Max: 40;  Step: 1;    Default: 12;   Descr: 'Rounded corner radius'),
    (Name: 'shadow_radius';   Min: 0;   Max: 60;  Step: 1;    Default: 20;   Descr: 'Shadow size (0 = off)'),
    (Name: 'shadow_opacity';  Min: 0;   Max: 1;   Step: 0.01; Default: 0.6;  Descr: 'Shadow darkness'),
    (Name: 'shadow_offset_x'; Min: -60; Max: 60;  Step: 1;    Default: 0;    Descr: 'Shadow offset across'),
    (Name: 'shadow_offset_y'; Min: -60; Max: 60;  Step: 1;    Default: 0;    Descr: 'Shadow offset down'),
    (Name: 'blur_strength';   Min: 0;   Max: 10;  Step: 1;    Default: 3;    Descr: 'Background blur (0 = off)'),
    { needs a window manager that keeps other workspaces mapped; 0 = plain switch }
    (Name: 'cube_time';       Min: 0;   Max: 3;   Step: 0.05; Default: 0.5;  Descr: 'Desktop cube turn time (s)'),
    (Name: 'cube_zoom';       Min: 0;   Max: 0.5; Step: 0.01; Default: 0.2;  Descr: 'Cube: pull back while turning'));

type
  { settings that name a file; '' means none }
  TPathId = (piCubeImage);

  TPathSetting = record
    Name, Descr: string;
  end;

const
  PathSettings: array[TPathId] of TPathSetting = (
    (Name: 'cube_image'; Descr: 'Picture behind the cube'));

var
  Values: array[TSettingId] of Double;
  Paths: array[TPathId] of string;

function ConfigPath: string;
procedure LoadConfig;
{ Runs one protocol line. The reply always ends in "ok" or "err ..."; Changed
  is set when the screen needs repainting. }
function Command(const Line: string; out Changed: Boolean): string;

implementation

uses
  Classes, SysUtils, Math, BaseUnix, tclog;

var
  Dot: TFormatSettings;

function Num(V: Double): string;
begin
  Result := FormatFloat('0.###', V, Dot);
end;

function ConfigPath: string;
var
  Base: string;
begin
  Result := GetEnvironmentVariable('TIECOMP_CONFIG');
  if Result <> '' then Exit;
  Base := GetEnvironmentVariable('XDG_CONFIG_HOME');
  if Base = '' then Base := GetEnvironmentVariable('HOME') + '/.config';
  Result := Base + '/tiecomp/tiecomp.conf';
end;

function FindSetting(const Name: string; out Id: TSettingId): Boolean;
var
  I: TSettingId;
begin
  for I := Low(TSettingId) to High(TSettingId) do
    if Settings[I].Name = Name then
    begin
      Id := I;
      Exit(True);
    end;
  Id := Low(TSettingId);
  Result := False;
end;

function FindPath(const Name: string; out Id: TPathId): Boolean;
var
  I: TPathId;
begin
  for I := Low(TPathId) to High(TPathId) do
    if PathSettings[I].Name = Name then
    begin
      Id := I;
      Exit(True);
    end;
  Id := Low(TPathId);
  Result := False;
end;

{ Whether the file is there is not checked here: a saved path must survive a
  drive that is not mounted yet }
function AssignPath(Id: TPathId; Text: string): string;
begin
  if Copy(Text, 1, 2) = '~/' then Text := GetEnvironmentVariable('HOME') + Copy(Text, 2, MaxInt);
  if (Text <> '') and (Text[1] <> '/') then Exit(PathSettings[Id].Name + ' needs a full path');
  Paths[Id] := Text;
  Result := '';
end;

{ '' on success, otherwise why not }
function Assign(const Name, Text: string): string;
var
  Id: TSettingId;
  Path: TPathId;
  V: Double;
begin
  if FindPath(Name, Path) then Exit(AssignPath(Path, Text));
  if not FindSetting(Name, Id) then Exit('unknown setting ' + Name);
  if not TryStrToFloat(Text, V, Dot) or IsNan(V) or IsInfinite(V) then Exit('not a number: ' + Text);
  if (V < Settings[Id].Min) or (V > Settings[Id].Max) then
    Exit(Name + ' must be ' + Num(Settings[Id].Min) + ' to ' + Num(Settings[Id].Max));
  Values[Id] := V;
  Result := '';
end;

{ Missing file means defaults; a bad line is reported and skipped }
procedure LoadConfig;
var
  Lines: TStringList;
  I, P: Integer;
  S, Why: string;
  Id: TSettingId;
  Path: TPathId;
begin
  for Id := Low(TSettingId) to High(TSettingId) do Values[Id] := Settings[Id].Default;
  for Path := Low(TPathId) to High(TPathId) do Paths[Path] := '';
  if not FileExists(ConfigPath) then Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(ConfigPath);
      for I := 0 to Lines.Count - 1 do
      begin
        S := Trim(Lines[I]);
        if (S = '') or (S[1] = '#') then Continue;
        P := Pos('=', S);
        if P = 0 then Why := 'no "="'
        else Why := Assign(Trim(Copy(S, 1, P - 1)), Trim(Copy(S, P + 1, MaxInt)));
        if Why <> '' then Log(Format('%s line %d: %s', [ConfigPath, I + 1, Why]));
      end;
    except
      on E: Exception do Log('cannot read ' + ConfigPath + ': ' + E.Message);
    end;
  finally
    Lines.Free;
  end;
end;

{ Written to a temporary file first, so a crash cannot leave half a config }
function SaveConfig: string;
var
  Lines: TStringList;
  Id: TSettingId;
  PathId: TPathId;
  Path: string;
begin
  Result := '';
  Path := ConfigPath;
  Lines := TStringList.Create;
  try
    Lines.Add('# tiecomp settings. "save" rewrites this file.');
    for Id := Low(TSettingId) to High(TSettingId) do
      Lines.Add(Settings[Id].Name + ' = ' + Num(Values[Id]));
    for PathId := Low(TPathId) to High(TPathId) do
      if Paths[PathId] <> '' then Lines.Add(PathSettings[PathId].Name + ' = ' + Paths[PathId]);
    try
      if not ForceDirectories(ExtractFileDir(ExpandFileName(Path))) then Exit('cannot create the config folder');
      Lines.SaveToFile(Path + '.new');
      if not RenameFile(Path + '.new', Path) then Result := 'cannot replace ' + Path;
    except
      on E: Exception do Result := E.Message;
    end;
  finally
    Lines.Free;
  end;
end;

function Command(const Line: string; out Changed: Boolean): string;
var
  Words: TStringList;
  Id: TSettingId;
  Path: TPathId;
  Why: string;

  { what follows the first two words, spaces and all }
  function Rest: string;
  var
    I, N: Integer;
  begin
    I := 1;
    for N := 1 to 2 do
    begin
      while (I <= Length(Line)) and (Line[I] in [' ', #9]) do Inc(I);
      while (I <= Length(Line)) and not (Line[I] in [' ', #9]) do Inc(I);
    end;
    Result := Trim(Copy(Line, I, MaxInt));
  end;

  { a picture newly chosen must be a plain file: opening a pipe would hang us }
  function Usable(const Name: string): string;
  var
    Full: string;
    Info: Stat;
  begin
    Result := '';
    Full := Name;
    if Copy(Full, 1, 2) = '~/' then Full := GetEnvironmentVariable('HOME') + Copy(Full, 2, MaxInt);
    if (Full = '') or (Full[1] <> '/') then Exit;    { AssignPath answers these }
    if FpStat(Full, Info) <> 0 then Exit('no such file: ' + Full);
    if not FpS_ISREG(Info.st_mode) then Exit('not a file: ' + Full);
  end;

  function Reply(const Error: string): string;
  begin
    if Error = '' then Result := 'ok'#10 else Result := 'err ' + Error + #10;
  end;

begin
  Changed := False;
  Words := TStringList.Create;
  try
    ExtractStrings([' ', #9, #13], [], PChar(Line), Words);
    if Words.Count = 0 then Exit(Reply('empty command'));
    if (Words[0] = 'list') and (Words.Count = 1) then
    begin
      Result := '';
      for Id := Low(TSettingId) to High(TSettingId) do
        with Settings[Id] do
          Result := Result + 'setting ' + Name + ' float ' + Num(Min) + ' ' + Num(Max) + ' ' + Num(Step) + ' ' +
            Num(Default) + ' ' + Num(Values[Id]) + ' ' + Descr + #10;
      { a tab ends the description: both it and the path may hold spaces }
      for Path := Low(TPathId) to High(TPathId) do
        Result := Result + 'setting ' + PathSettings[Path].Name + ' path ' + PathSettings[Path].Descr + #9 +
          Paths[Path] + #10;
      Result := Result + 'ok'#10;
    end
    else if (Words[0] = 'get') and (Words.Count = 2) then
    begin
      if FindPath(Words[1], Path) then Exit('value ' + Paths[Path] + #10'ok'#10);
      if not FindSetting(Words[1], Id) then Exit(Reply('unknown setting ' + Words[1]));
      Result := 'value ' + Num(Values[Id]) + #10'ok'#10;
    end
    else if (Words[0] = 'set') and (Words.Count >= 2) and FindPath(Words[1], Path) then
    begin
      Why := Usable(Rest);
      if Why = '' then Why := AssignPath(Path, Rest);
      Changed := Why = '';
      Result := Reply(Why);
    end
    else if (Words[0] = 'set') and (Words.Count = 3) then
    begin
      Why := Assign(Words[1], Words[2]);
      Changed := Why = '';
      Result := Reply(Why);
    end
    else if (Words[0] = 'save') and (Words.Count = 1) then Result := Reply(SaveConfig)
    else if (Words[0] = 'reload') and (Words.Count = 1) then
    begin
      LoadConfig;
      Changed := True;
      Result := Reply('');
    end
    else Result := Reply('commands: list, get NAME, set NAME VALUE, save, reload');
  finally
    Words.Free;
  end;
end;

var
  Id: TSettingId;
initialization
  Dot := DefaultFormatSettings;
  Dot.DecimalSeparator := '.';
  Dot.ThousandSeparator := #0;
  for Id := Low(TSettingId) to High(TSettingId) do Values[Id] := Settings[Id].Default;
end.
