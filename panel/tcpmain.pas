unit tcpmain;

{ One slider per setting, built from what "list" reports, so a new effect
  needs no change here. Changes apply as the slider moves. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs, tcsock;

type
  TRow = class
    Name: string;
    Min, Max, Step, Default: Double;
    Caption, Value: TLabel;
    Bar: TTrackBar;
    { a setting that names a file has these instead of a slider }
    Path: TEdit;
    Browse, Clear: TButton;
  end;

  TPanelForm = class(TForm)
  private
    FRows: TFPList;
    FBox: TScrollBox;     { the rows scroll, so more settings do not grow the window }
    FStatus: TLabel;
    FSave, FRevert, FDefaults: TButton;
    FTimer: TTimer;
    FFilling: Boolean;    { set while we move sliders ourselves }
    function Row(I: Integer): TRow;
    function Send(const Line: string; out Reply: string; TimeoutMs: Integer = 500): Boolean;
    function AddButton(const ALabel: string; X: Integer; Handler: TNotifyEvent): TButton;
    procedure SetConnected(Connected: Boolean);
    procedure BarChange(Sender: TObject);
    procedure BrowseClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure SetPath(R: TRow; const Value: string);
    procedure PathRow(const Line: string);
    procedure SaveClick(Sender: TObject);
    procedure RevertClick(Sender: TObject);
    procedure DefaultsClick(Sender: TObject);
    procedure Tick(Sender: TObject);
    procedure Refresh;
    procedure ShowValue(R: TRow; V: Double);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

implementation

const
  PanelWidth = 520;
  RowHeight = 56;
  ButtonSpace = 150;   { screen height kept for the buttons, title and panel }
  Margin = 12;

var
  Dot: TFormatSettings;

constructor TPanelForm.Create(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  FRows := TFPList.Create;
  Caption := 'tiecomp settings';
  Position := poScreenCenter;
  ClientWidth := PanelWidth;
  ClientHeight := 100;

  FBox := TScrollBox.Create(Self);
  FBox.Parent := Self;
  FBox.BorderStyle := bsNone;
  FBox.SetBounds(0, 0, PanelWidth, Margin + RowHeight);
  FBox.HorzScrollBar.Visible := False;
  FStatus := TLabel.Create(Self);
  FStatus.Parent := Self;
  FSave := AddButton('Save', Margin, @SaveClick);
  FRevert := AddButton('Revert to saved', Margin + 100, @RevertClick);
  FDefaults := AddButton('Defaults', Margin + 250, @DefaultsClick);

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 1000;
  FTimer.OnTimer := @Tick;
  Refresh;
end;

destructor TPanelForm.Destroy;
var
  I: Integer;
begin
  for I := 0 to FRows.Count - 1 do Row(I).Free;
  FRows.Free;
  inherited;
end;

function TPanelForm.Row(I: Integer): TRow;
begin
  Result := TRow(FRows[I]);
end;

function TPanelForm.AddButton(const ALabel: string; X: Integer; Handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.Caption := ALabel;
  Result.Left := X;
  Result.Width := IfThen(Length(ALabel) > 10, 140, 90);
  Result.Height := 32;
  Result.OnClick := Handler;
end;

function TPanelForm.Send(const Line: string; out Reply: string; TimeoutMs: Integer): Boolean;
begin
  Result := Request(SocketPath, Line, Reply, TimeoutMs);
  if not Result then SetConnected(False)
  else if Pos('err ', Reply) = 1 then FStatus.Caption := Trim(Copy(Reply, 5, MaxInt));
end;

procedure TPanelForm.SetConnected(Connected: Boolean);
var
  I: Integer;
begin
  for I := 0 to FRows.Count - 1 do
    if Row(I).Bar <> nil then Row(I).Bar.Enabled := Connected
    else
    begin
      Row(I).Browse.Enabled := Connected;
      Row(I).Clear.Enabled := Connected;
    end;
  FSave.Enabled := Connected;
  FRevert.Enabled := Connected;
  FDefaults.Enabled := Connected;
  if not Connected then FStatus.Caption := 'tiecomp is not running; retrying'
  else if Pos('not running', FStatus.Caption) > 0 then FStatus.Caption := '';
end;

procedure TPanelForm.ShowValue(R: TRow; V: Double);
var
  P: Integer;
begin
  P := Round((V - R.Min) / R.Step);
  FFilling := True;
  if R.Bar.Position <> P then R.Bar.Position := P;
  FFilling := False;
  R.Value.Caption := FormatFloat('0.00', V);
end;

{ setting NAME path DESCRIPTION<tab>FILE }
procedure TPanelForm.PathRow(const Line: string);
var
  Head, Value, Key: string;
  P, J, Y: Integer;
  R: TRow;
begin
  P := Pos(#9, Line);
  if P = 0 then Exit;
  Value := Copy(Line, P + 1, MaxInt);
  Head := Copy(Line, Length('setting ') + 1, P - Length('setting ') - 1);
  P := Pos(' path ', Head);
  if P = 0 then Exit;
  Key := Copy(Head, 1, P - 1);
  R := nil;
  for J := 0 to FRows.Count - 1 do
    if Row(J).Name = Key then R := Row(J);
  if R = nil then
  begin
    R := TRow.Create;
    R.Name := Key;
    Y := Margin + FRows.Count * RowHeight;
    R.Caption := TLabel.Create(Self);
    R.Caption.Parent := FBox;
    R.Caption.Caption := Copy(Head, P + Length(' path '), MaxInt);
    R.Caption.SetBounds(Margin, Y, 300, 20);
    R.Path := TEdit.Create(Self);
    R.Path.Parent := FBox;
    R.Path.ReadOnly := True;
    R.Path.TextHint := 'none';
    R.Path.SetBounds(Margin, Y + 22, PanelWidth - 204, 28);
    R.Browse := TButton.Create(Self);
    R.Browse.Parent := FBox;
    R.Browse.Caption := 'Browse...';
    R.Browse.SetBounds(PanelWidth - 186, Y + 22, 90, 28);
    R.Browse.OnClick := @BrowseClick;
    R.Clear := TButton.Create(Self);
    R.Clear.Parent := FBox;
    R.Clear.Caption := 'Clear';
    R.Clear.SetBounds(PanelWidth - 90, Y + 22, 66, 28);
    R.Clear.OnClick := @ClearClick;
    FRows.Add(R);
  end;
  if R.Path.Text <> Value then R.Path.Text := Value;
end;

procedure TPanelForm.SetPath(R: TRow; const Value: string);
var
  Reply: string;
begin
  { reading a large picture takes the compositor a moment }
  if not Send(Trim('set ' + R.Name + ' ' + Value), Reply, 15000) then Exit;
  if Pos('ok', Reply) <> 1 then Exit;
  R.Path.Text := Value;
  FStatus.Caption := 'Not saved';
end;

procedure TPanelForm.BrowseClick(Sender: TObject);
var
  I: Integer;
  R: TRow;
  Dialog: TOpenDialog;
begin
  for I := 0 to FRows.Count - 1 do
  begin
    R := Row(I);
    if R.Browse <> Sender then Continue;
    Dialog := TOpenDialog.Create(Self);
    try
      Dialog.Title := R.Caption.Caption;
      Dialog.Filter := 'Pictures (PNG, JPEG, BMP)|*.png;*.jpg;*.jpeg;*.bmp;*.PNG;*.JPG;*.JPEG;*.BMP|All files|*';
      Dialog.Options := Dialog.Options + [ofFileMustExist];
      Dialog.InitialDir := GetEnvironmentVariable('HOME') + '/Pictures';
      if not DirectoryExists(Dialog.InitialDir) then Dialog.InitialDir := GetEnvironmentVariable('HOME');
      if R.Path.Text <> '' then Dialog.InitialDir := ExtractFileDir(R.Path.Text);
      if Dialog.Execute then SetPath(R, Dialog.FileName);
    finally
      Dialog.Free;
    end;
  end;
end;

procedure TPanelForm.ClearClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FRows.Count - 1 do
    if Row(I).Clear = Sender then SetPath(Row(I), '');
end;

{ Reads the settings table, creating rows the first time they appear }
procedure TPanelForm.Refresh;
var
  Reply, Line: string;
  Lines, Words: TStringList;
  I, J, K, Bottom: Integer;
  R: TRow;

  function Number(N: Integer): Double;
  begin
    Result := StrToFloatDef(Words[N], 0, Dot);
  end;

begin
  if not Send('list', Reply) then Exit;
  Lines := TStringList.Create;
  Words := TStringList.Create;
  try
    Lines.Text := Reply;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Lines[I];
      if (Copy(Line, 1, 8) = 'setting ') and (Pos(#9, Line) > 0) then
      begin
        PathRow(Line);
        Continue;
      end;
      Words.Clear;
      ExtractStrings([' '], [], PChar(Line), Words);
      { setting NAME float MIN MAX STEP DEFAULT VALUE DESCRIPTION... }
      if (Words.Count < 9) or (Words[0] <> 'setting') or (Words[2] <> 'float') then Continue;
      R := nil;
      for J := 0 to FRows.Count - 1 do
        if Row(J).Name = Words[1] then R := Row(J);
      if R = nil then
      begin
        R := TRow.Create;
        R.Name := Words[1];
        R.Min := Number(3);
        R.Max := Number(4);
        R.Step := Number(5);
        R.Default := Number(6);
        if R.Step <= 0 then R.Step := 0.01;
        R.Caption := TLabel.Create(Self);
        R.Caption.Parent := FBox;
        R.Caption.Caption := Words[8];
        for K := 9 to Words.Count - 1 do R.Caption.Caption := R.Caption.Caption + ' ' + Words[K];
        R.Caption.SetBounds(Margin, Margin + FRows.Count * RowHeight, 300, 20);
        R.Bar := TTrackBar.Create(Self);
        R.Bar.Parent := FBox;
        R.Bar.SetBounds(Margin, Margin + FRows.Count * RowHeight + 22, PanelWidth - 104, 28);
        R.Bar.TickStyle := tsNone;
        R.Bar.Min := 0;
        R.Bar.Max := Round((R.Max - R.Min) / R.Step);
        R.Bar.PageSize := Math.Max(1, R.Bar.Max div 10);
        R.Value := TLabel.Create(Self);
        R.Value.Parent := FBox;
        R.Value.SetBounds(PanelWidth - 80, Margin + FRows.Count * RowHeight + 26, 54, 20);
        ShowValue(R, Number(7));
        R.Bar.OnChange := @BarChange;
        FRows.Add(R);
      end
      else
        ShowValue(R, Number(7));
    end;
  finally
    Words.Free;
    Lines.Free;
  end;
  { as many rows as the screen has room for; the rest scroll }
  FBox.Height := Margin + Math.Min(FRows.Count, Math.Max(1, (Screen.Height - ButtonSpace) div RowHeight)) * RowHeight;
  Bottom := FBox.Height + 8;
  FSave.Top := Bottom;
  FRevert.Top := Bottom;
  FDefaults.Top := Bottom;
  FStatus.SetBounds(Margin, Bottom + 40, PanelWidth - 2 * Margin, 20);
  ClientHeight := Bottom + 66;
  SetConnected(True);
end;

procedure TPanelForm.BarChange(Sender: TObject);
var
  I: Integer;
  R: TRow;
  V: Double;
  Reply: string;
begin
  if FFilling then Exit;
  for I := 0 to FRows.Count - 1 do
  begin
    R := Row(I);
    if R.Bar <> Sender then Continue;
    V := EnsureRange(R.Min + R.Bar.Position * R.Step, R.Min, R.Max);
    R.Value.Caption := FormatFloat('0.00', V);
    if Send('set ' + R.Name + ' ' + FormatFloat('0.###', V, Dot), Reply) and (Pos('ok', Reply) = 1) then
      FStatus.Caption := 'Not saved';
  end;
end;

procedure TPanelForm.SaveClick(Sender: TObject);
var
  Reply: string;
begin
  if Send('save', Reply) and (Pos('ok', Reply) = 1) then FStatus.Caption := 'Saved';
end;

procedure TPanelForm.RevertClick(Sender: TObject);
var
  Reply: string;
begin
  if Send('reload', Reply, 15000) then
  begin
    FStatus.Caption := '';
    Refresh;
  end;
end;

procedure TPanelForm.DefaultsClick(Sender: TObject);
var
  I: Integer;
begin
  { moving the sliders sends the values }
  for I := 0 to FRows.Count - 1 do
    if Row(I).Bar <> nil then Row(I).Bar.Position := Round((Row(I).Default - Row(I).Min) / Row(I).Step)
    else SetPath(Row(I), '');
end;

{ Picks up a restarted compositor, and changes made with tiecomp --msg }
procedure TPanelForm.Tick(Sender: TObject);
begin
  Refresh;
end;

initialization
  Dot := DefaultFormatSettings;
  Dot.DecimalSeparator := '.';
  Dot.ThousandSeparator := #0;
end.
