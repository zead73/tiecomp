program tcpanel;

{ tiecomp's control panel. It only talks to the compositor's socket. }

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, tcpmain;

var
  PanelForm: TPanelForm;
begin
  Application.Title := 'tiecomp settings';
  Application.Initialize;
  Application.CreateForm(TPanelForm, PanelForm);
  Application.Run;
end.
