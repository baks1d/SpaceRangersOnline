unit fPlayerProfile;

{$I GameOptions.inc}

interface

uses
  GI_MessageLoop;

type
  TPlayerProfileGI = class(TMessageLoopGI)
    TitleText: WideString;
    BodyText: WideString;
    TestShotTimer: PCallbackTimerGI;
    procedure OnOpen; override;
    procedure CloseClicked(Sender: TObjectGI);
    procedure DialogKeyDown(Sender: TObjectGI; VirtualKey: Cardinal);
    procedure TestShotTimerEvent(Timer: PCallbackTimerGI; UserData: PtrInt);
  end;

// Modal player profile / server statistics menu. Returns mbgResultOK on close.
function ShowPlayerProfileGI(Parent: TMessageLoopGI;
    const Title, Body: WideString): Cardinal;

implementation

uses
  Classes,
  SysUtils,
  Math,
  Types,
  GameInput,
  GlobalsV,
  GR_Main,
  GI_Main,
  GI_MessageBox,
  GI_Window,
  GI_Label,
  GI_GraphButton,
  GI_Image,
  GI_Panel,
  aMyFunction;

procedure TPlayerProfileGI.OnOpen;
const
  MarginPx = 24;
  BodyWidth = 620;
var
  Window: TWindowGI;
  TitleLabel: TLabelGI;
  BodyLabel: TLabelGI;
  CloseButton: TGraphButtonGI;
  Borders: TRect;
  WindowSize: TPoint;
  BodyHeight, LineCount, I: Integer;
begin
  ContentPanel.KeyDownCallback := DialogKeyDown;
  Borders := Classes.Rect(0, 0, 0, 0);
  LineCount := 1;
  for I := 1 to Length(BodyText) do
    if BodyText[I] = #10 then
      Inc(LineCount);
  BodyHeight := LineCount * 17 + 6;

  Window := TWindowGI.Create(ContentPanel);
  Window.SetDepth(1);
  Window.SetConfigPath('Style.Window.' + GiResourceSuffix + 'MessageBox');
  Borders := Window.WorkSubRect;

  BodyLabel := TLabelGI.Create(ContentPanel);
  BodyLabel.SetDepth(0);
  BodyLabel.SetFontName(SmallFontName);
  BodyLabel.SetTextColor(CurrentPixelFormat.PackRgbBytes(0, 0, 0));
  BodyLabel.SetWordWrapEnabled(True);
  BodyLabel.SetTextAlignX(taxLeft);
  BodyLabel.SetTextAlignY(tayTop);
  BodyLabel.SetSize(Classes.Point(BodyWidth, BodyHeight));
  BodyLabel.SetText(BodyText);

  TitleLabel := TLabelGI.Create(ContentPanel);
  TitleLabel.SetDepth(0);
  TitleLabel.SetFontName(NormalBoldFontName);
  TitleLabel.SetTextColor(CurrentPixelFormat.PackRgbBytes(0, 0, 0));
  TitleLabel.SetTextAlignX(taxLeft);
  TitleLabel.SetTextAlignY(tayCenterEx);
  TitleLabel.SetWordWrapEnabled(False);
  TitleLabel.SetSize(Classes.Point(BodyWidth, 26));
  TitleLabel.SetText(TitleText);

  WindowSize := Classes.Point(
      BodyWidth + Borders.Left + Borders.Right + MarginPx * 2,
      26 + BodyHeight + Borders.Top + Borders.Bottom + MarginPx * 3 + 44
  );
  Window.SetPosition(Classes.Point(0, 0));
  Window.SetSize(WindowSize);
  Window.UpdateAutoGeometry;
  WindowSize := Window.ClientSize;

  TitleLabel.SetPosition(Classes.Point(Borders.Left + MarginPx, Borders.Top + MarginPx));
  BodyLabel.SetPosition(Classes.Point(Borders.Left + MarginPx, Borders.Top + MarginPx + 26 + 6));

  CloseButton := TGraphButtonGI.Create(ContentPanel);
  CloseButton.EnterSound := 'Sound.ButtonEnter';
  CloseButton.LeaveSound := 'Sound.ButtonLeave';
  CloseButton.ClickSound := 'Sound.ButtonClick';
  CloseButton.UpOnlyDown := True;
  CloseButton.SetDepth(0);
  CloseButton.SetImageNormalPath('GI,Bm.FormMessageBox.' + GiResourceSuffix + 'OkN');
  CloseButton.SetImageNormalActivePath('GI,Bm.FormMessageBox.' + GiResourceSuffix + 'OkA');
  CloseButton.SetImageDownPath('GI,Bm.FormMessageBox.' + GiResourceSuffix + 'OkD');
  CloseButton.SetSize(CloseButton.GetMaxStateImageSize);
  CloseButton.SetPosition(Classes.Point(
      WindowSize.X div 2 - CloseButton.ClientSize.X div 2,
      WindowSize.Y - Borders.Bottom - CloseButton.ClientSize.Y - 8
  ));
  CloseButton.HitKind := gbhRect;
  CloseButton.UpdateStateImagePlacement;
  CloseButton.UpdateStateVisuals;
  CloseButton.UpCallback := CloseClicked;

  ViewportRect.Left := GameScreenWidth shr 1 - WindowSize.X div 2;
  ViewportRect.Top := GameScreenHeight shr 1 - WindowSize.Y div 2;
  ViewportRect.Right := ViewportRect.Left + WindowSize.X;
  ViewportRect.Bottom := ViewportRect.Top + WindowSize.Y;
  ContentPanel.SetPosition(ViewportRect.TopLeft);
  ContentPanel.SetSize(WindowSize);
  ContentPanel.UpdateAbsolutePosition;
  ContentPanel.UpdateSubtreeHitBounds;
  InvalidateViewport;

  if GetEnvironmentVariable('RANGERS_ONLINE_PROFILE_SHOT') <> '' then
    TestShotTimer := ScheduleCallbackTimer(400, $FFFFFF, TestShotTimerEvent);
end;

procedure TPlayerProfileGI.TestShotTimerEvent(Timer: PCallbackTimerGI; UserData: PtrInt);
begin
  CancelCallbackTimer(Timer);
  TestShotTimer := nil;
  CaptureScreenshot;
  if GetEnvironmentVariable('RANGERS_ONLINE_PROFILE_SHOT') <> '' then
    RequestClose(mbgResultOK);
end;

procedure TPlayerProfileGI.CloseClicked(Sender: TObjectGI);
begin
  RequestClose(mbgResultOK);
end;

procedure TPlayerProfileGI.DialogKeyDown(Sender: TObjectGI; VirtualKey: Cardinal);
begin
  if (VirtualKey = VK_ESCAPE) or (VirtualKey = VK_RETURN) or (VirtualKey = VK_SPACE) then
    RequestClose(mbgResultOK);
end;

function ShowPlayerProfileGI(Parent: TMessageLoopGI;
    const Title, Body: WideString): Cardinal;
var
  Dialog: TPlayerProfileGI;
  CursorState: TCursorStateGI;
begin
  Parent.RootUiObject.OnModalSuspend;
  Parent.CaptureCursorState(@CursorState);
  Parent.SetCursorActive(False);
  Parent.DrawQueuedUpdateRects;
  Dialog := TPlayerProfileGI.Create;
  Dialog.ParentLoop := Parent;
  Dialog.TitleText := Title;
  Dialog.BodyText := Body;
  Parent.ChildLoop := Dialog;
  Dialog.InitializeDefaults;
  try
    Result := Dialog.Run;
    Parent.InvalidateViewport;
  finally
    Parent.ChildLoop := nil;
    Dialog.Free;
  end;
  Parent.RestoreCursorState(@CursorState);
  Parent.UpdateCursorPosition;
  Parent.RootUiObject.OnModalResume;
  if Result = 254 then
    BreakUiMessage;
end;

end.
