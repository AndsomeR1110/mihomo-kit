; 渡光 mihomo-kit 的图形安装包。由 .github/release/build-setup.ps1 编译：
;   ISCC /DAppVersion=1.2.0 /DSource=<解开的发布包> /DTray=<编译好的 MihomoTray.exe> [/DLite] setup\mihomo-kit.iss
; 向导只放文件和问问题；补齐文件、写节点、装服务由 scripts\setup.ps1 在后台做，和命令行安装是同一套脚本。
; 静默安装：mihomo-kit-setup.exe /VERYSILENT [/DIR=C:\mihomo] [/NODES=存着订阅链接的文件]；静默卸载：unins000.exe /VERYSILENT [/PURGE]
#ifndef AppVersion
  #error 缺少 AppVersion
#endif
#define AppName "渡光 mihomo-kit"
#define Home "https://github.com/AndsomeR1110/mihomo-kit"

[Setup]
AppId={{6E0C6E0B-6C0B-4B53-9C1B-6D69686F6D6F}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=mihomo-kit
AppPublisherURL={#Home}
AppSupportURL={#Home}
VersionInfoVersion={#AppVersion}
VersionInfoDescription={#AppName} 安装程序
DefaultDirName={code:DefaultDir}
UsePreviousAppDir=no
AppendDefaultDirName=no
DirExistsWarning=no
DefaultGroupName={#AppName}
DisableWelcomePage=yes
DisableDirPage=no
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0
WizardStyle=modern
WizardSizePercent=110
SetupIconFile=..\panel-icon.ico
UninstallDisplayIcon={app}\panel-icon.ico
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no
SetupLogging=yes
OutputDir=..\dist
#ifdef Lite
OutputBaseFilename=mihomo-kit-setup-lite
#else
OutputBaseFilename=mihomo-kit-setup
#endif

[Languages]
Name: "zh"; MessagesFile: "compiler:Default.isl,chinese.isl"

[Files]
Source: "inspect.ps1"; Flags: dontcopy
; 套件自己的文件：总是换成这一版。内核、面板、规则集、DNS 方案可能更新过或改过，只补缺的
Source: "{#Source}\*"; DestDir: "{app}"; Excludes: "\bin\mihomo.exe,\bin\mihomo-service.exe,\config\ui\*,\config\ruleset\*,\config\dns\*"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Tray}"; DestDir: "{app}\tray"; DestName: "MihomoTray.exe"; Flags: ignoreversion
Source: "{#Source}\config\dns\*"; DestDir: "{app}\config\dns"; Flags: onlyifdoesntexist
#ifndef Lite
Source: "{#Source}\bin\mihomo.exe"; DestDir: "{app}\bin"; Flags: onlyifdoesntexist
Source: "{#Source}\bin\mihomo-service.exe"; DestDir: "{app}\bin"; Flags: onlyifdoesntexist
Source: "{#Source}\config\ruleset\*"; DestDir: "{app}\config\ruleset"; Flags: onlyifdoesntexist
Source: "{#Source}\config\ui\*"; DestDir: "{app}\config\ui"; Check: NeedPanel; Flags: ignoreversion recursesubdirs createallsubdirs
#endif

[Icons]
Name: "{commondesktop}\渡光面板"; Filename: "{app}\bin\mihomo-kit.exe"; Parameters: "open"; WorkingDir: "{app}"; IconFilename: "{app}\panel-icon.ico"; Comment: "开关代理、切国家、看流量、更新"
Name: "{group}\渡光面板"; Filename: "{app}\bin\mihomo-kit.exe"; Parameters: "open"; WorkingDir: "{app}"; IconFilename: "{app}\panel-icon.ico"
Name: "{group}\渡光托盘"; Filename: "{app}\tray\MihomoTray.exe"; WorkingDir: "{app}\tray"; IconFilename: "{app}\panel-icon.ico"
Name: "{group}\一键诊断修复"; Filename: "{app}\bin\mihomo-kit.exe"; Parameters: "open rescue"; WorkingDir: "{app}"; IconFilename: "{app}\panel-icon.ico"
Name: "{group}\卸载渡光"; Filename: "{uninstallexe}"

[Run]
Filename: "{app}\bin\mihomo-kit.exe"; Parameters: "open"; Description: "打开渡光面板，看 30 秒上手说明"; Flags: postinstall nowait runasoriginaluser skipifsilent; Check: Installed

[Code]
var
  Info: TArrayOfString;
  KitDir, KitVersion: String;
  Checks: TNewStaticText;
  Recheck: TNewButton;
  NodesPage: TWizardPage;
  Nodes: TNewMemo;
  Found: TNewStaticText;
  Failure, Notes: String;
  HasNodes, HadPanel, Inspected: Boolean;

const
  Schemes = 'vless:// vmess:// trojan:// ss:// ssr:// hysteria:// hysteria2:// hy2:// tuic:// anytls:// socks:// socks5:// socks5h:// mierus://';

function PowerShell: String;
begin
  Result := ExpandConstant('{sysnative}\WindowsPowerShell\v1.0\powershell.exe');
end;

function PSArgs(const Script, More: String): String;
begin
  Result := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + Script + '" ' + More;
end;

function Value(const Lines: TArrayOfString; const Key: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    if Pos(Key + '=', Lines[I]) = 1 then
    begin
      Result := Trim(Copy(Lines[I], Length(Key) + 2, MaxInt));
      Exit;
    end;
end;

// 已有安装在哪：系统服务指向的目录，或上次用这个安装包装的地方
function RegisteredDir: String;
var
  S: String;
begin
  Result := '';
  if RegQueryStringValue(HKLM, 'SYSTEM\CurrentControlSet\Services\mihomo', 'ImagePath', S) then
  begin
    S := RemoveQuotes(Trim(S));
    if FileExists(S) then
      Result := ExtractFileDir(ExtractFileDir(S));
  end;
  if (Result = '') or not FileExists(Result + '\scripts\common.ps1') then
  begin
    Result := '';
    if RegQueryStringValue(HKLM, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{6E0C6E0B-6C0B-4B53-9C1B-6D69686F6D6F}_is1', 'Inno Setup: App Path', S) and
       FileExists(S + '\scripts\common.ps1') then
      Result := S;
  end;
end;

function DefaultDir(Param: String): String;
begin
  Result := RegisteredDir;
  if Result = '' then
    Result := ExpandConstant('{sd}\mihomo');
end;

procedure Inspect;
var
  OutFile, Text: String;
  Code: Integer;
begin
  ExtractTemporaryFile('inspect.ps1');
  OutFile := ExpandConstant('{tmp}\inspect.txt');
  DeleteFile(OutFile);
  SetArrayLength(Info, 0);
  Checks.Caption := '正在检查…';
  WizardForm.Refresh;
  Exec(PowerShell, PSArgs(ExpandConstant('{tmp}\inspect.ps1'), '-Out "' + OutFile + '" -Root "' + RegisteredDir + '"'), '', SW_HIDE, ewWaitUntilTerminated, Code);
  LoadStringsFromFile(OutFile, Info);
  Inspected := GetArrayLength(Info) > 0;
  KitDir := Value(Info, 'kit');
  KitVersion := Value(Info, 'version');

  Text := '';
  if KitDir <> '' then
    Text := Text + '✓ 已经装过 ' + KitVersion + '：这次是升级，节点、配置和用量记录都会保留' + #13#10
  else if Value(Info, 'foreign') <> '' then
    Text := Text + '! 这台电脑上有另一个叫 mihomo 的服务，装好后会换成渡光的' + #13#10;
  if Value(Info, 'verge') = '1' then
    Text := Text + '✗ Clash Verge 正在运行：先在它里面关掉系统代理，再从右下角托盘图标彻底退出' + #13#10
  else
    Text := Text + '✓ 没有正在运行的 Clash Verge' + #13#10;
  if Value(Info, 'ports') <> '' then
    Text := Text + '✗ 要用的端口被占着（' + Value(Info, 'ports') + '）：先退出那个程序' + #13#10
  else
    Text := Text + '✓ 端口没有冲突' + #13#10;
  Checks.Caption := Text;
end;

procedure RecheckClick(Sender: TObject);
begin
  Recheck.Enabled := False;
  Inspect;
  Recheck.Enabled := True;
end;

// 粘贴时当场告诉人认出了什么。这里只数一数，真正的识别和校验由导入脚本做
procedure NodesChange(Sender: TObject);
var
  I, P, Subs, Links, Other: Integer;
  L, Scheme: String;
begin
  Subs := 0; Links := 0; Other := 0;
  for I := 0 to Nodes.Lines.Count - 1 do
  begin
    L := Lowercase(Trim(Nodes.Lines[I]));
    if L = '' then Continue;
    P := Pos('://', L);
    Scheme := Copy(L, 1, P + 2);
    if P = 0 then Other := Other + 1
    else if (Scheme = 'https://') or (Scheme = 'http://') or (Pos('url=', L) > 0) then Subs := Subs + 1
    else if Pos(' ' + Scheme, ' ' + Schemes) > 0 then Links := Links + 1
    else Other := Other + 1;
  end;
  L := '';
  if Subs > 0 then L := IntToStr(Subs) + ' 个订阅';
  if Links > 0 then
  begin
    if L <> '' then L := L + '、';
    L := L + IntToStr(Links) + ' 条节点链接';
  end;
  if L <> '' then L := '认出 ' + L
  else if Other > 0 then L := '看起来是 Clash 配置或 base64 内容，安装时再识别'
  else if KitDir <> '' then L := '不填就沿用现在的节点'
  else L := '可以先空着，装好后在渡光面板里再填';
  Found.Caption := L;
  if (Subs + Links + Other = 0) and (KitDir = '') then
    WizardForm.NextButton.Caption := '稍后再填，安装'
  else
    WizardForm.NextButton.Caption := '一键安装';
end;

procedure InitializeWizard;
var
  Top: Integer;
  Tip: TNewStaticText;
begin
  Top := WizardForm.DirEdit.Top + WizardForm.DirEdit.Height + ScaleY(18);
  Checks := TNewStaticText.Create(WizardForm);
  Checks.Parent := WizardForm.SelectDirPage;
  Checks.AutoSize := False;
  Checks.WordWrap := True;
  Checks.Left := 0;
  Checks.Top := Top;
  Checks.Width := WizardForm.SelectDirPage.ClientWidth;
  Checks.Height := WizardForm.DiskSpaceLabel.Top - Top - ScaleY(12); // 下面留给「至少需要多少空间」
  Checks.Anchors := [akLeft, akTop, akRight];
  Recheck := TNewButton.Create(WizardForm);
  Recheck.Parent := WizardForm.SelectDirPage;
  Recheck.Caption := '重新检查';
  Recheck.Width := ScaleX(90);
  Recheck.Height := WizardForm.NextButton.Height;
  Recheck.Left := WizardForm.SelectDirPage.ClientWidth - Recheck.Width;
  Recheck.Top := WizardForm.DiskSpaceLabel.Top + WizardForm.DiskSpaceLabel.Height - Recheck.Height;
  Recheck.Anchors := [akRight, akBottom];
  Recheck.OnClick := @RecheckClick;

  NodesPage := CreateCustomPage(wpSelectDir, '第 2 步，共 3 步：粘贴订阅或节点', '机场或朋友给你的链接，贴进来就行，可以好几条');
  Tip := TNewStaticText.Create(NodesPage);
  Tip.Parent := NodesPage.Surface;
  Tip.AutoSize := False;
  Tip.WordWrap := True;
  Tip.Width := NodesPage.SurfaceWidth;
  Tip.Height := ScaleY(36);
  Tip.Caption := '认得 https:// 订阅、clash:// 一键导入、vless:// vmess:// trojan:// ss:// hysteria2:// tuic:// 等链接，也可以贴 Clash 配置。内容只存在这台电脑上。';
  Nodes := TNewMemo.Create(NodesPage);
  Nodes.Parent := NodesPage.Surface;
  Nodes.Top := Tip.Top + Tip.Height + ScaleY(6);
  Nodes.Width := NodesPage.SurfaceWidth;
  Nodes.Height := NodesPage.SurfaceHeight - Nodes.Top - ScaleY(28);
  Nodes.Anchors := [akLeft, akTop, akRight, akBottom];
  Nodes.ScrollBars := ssVertical;
  Nodes.WantReturns := True;
  Nodes.MaxLength := 1000000;
  Nodes.OnChange := @NodesChange;
  Found := TNewStaticText.Create(NodesPage);
  Found.Parent := NodesPage.Surface;
  Found.Top := Nodes.Top + Nodes.Height + ScaleY(8);
  Found.Width := NodesPage.SurfaceWidth;
  Found.Anchors := [akLeft, akBottom];
  // 自动检查照着这两行看有没有叠在一起、有没有放不下
  Log(Format('布局1 检查结果 %d+%d，空间提示 %d+%d，页面高 %d', [Checks.Top, Checks.Height, WizardForm.DiskSpaceLabel.Top, WizardForm.DiskSpaceLabel.Height, WizardForm.SelectDirPage.ClientHeight]));
  Log(Format('布局2 输入框 %d+%d，识别结果 %d，页面高 %d', [Nodes.Top, Nodes.Height, Found.Top, NodesPage.SurfaceHeight]));
end;

function BadDir(const Dir: String): String;
var
  I: Integer;
begin
  Result := '';
  if Pos(' ', Dir) > 0 then
    Result := '文件夹的路径里不能有空格，系统服务会找不到它。用 ' + ExpandConstant('{sd}\mihomo') + ' 就行。'
  else if Length(RemoveBackslashUnlessRoot(Dir)) <= 3 then
    Result := '不能直接装在盘符下面，请放进一个文件夹，例如 ' + Copy(Dir, 1, 2) + '\mihomo。'
  else
    for I := 1 to Length(Dir) do
      if Ord(Dir[I]) > 127 then
      begin
        Result := '文件夹的路径请只用英文和数字，例如 ' + ExpandConstant('{sd}\mihomo') + '。';
        Break;
      end;
end;

function DirInUse(const Dir: String): Boolean;
var
  F: TFindRec;
begin
  Result := False;
  if FileExists(Dir + '\scripts\common.ps1') or not FindFirst(Dir + '\*', F) then Exit;
  try
    repeat
      if (F.Name <> '.') and (F.Name <> '..') and (CompareText(F.Name, 'config') <> 0) and (CompareText(F.Name, 'data') <> 0) then
      begin
        Result := True;
        Exit;
      end;
    until not FindNext(F);
  finally
    FindClose(F);
  end;
end;

// 1 = A 比 B 新
function Newer(A, B: String): Boolean;
var
  X, Y: Int64;
begin
  Result := StrToVersion(A, X) and StrToVersion(B, Y) and (ComparePackedVersion(X, Y) > 0);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Dir, Why: String;
begin
  Result := True;
  if CurPageID <> wpSelectDir then Exit;
  Dir := RemoveBackslashUnlessRoot(WizardDirValue);
  Why := '';
  Inspect;
  // 已经装在那里的老用户，路径再特别也不挡
  if CompareText(Dir, KitDir) <> 0 then
  begin
    Why := BadDir(Dir);
    if (Why = '') and DirInUse(Dir) then
      Why := '这个文件夹里已经有别的东西，请换一个空的，例如 ' + ExpandConstant('{sd}\mihomo') + '。';
  end;
  if (Why = '') and (Value(Info, 'verge') = '1') then
    Why := 'Clash Verge 还开着，两个不能一起用。先在它里面关掉系统代理，再从右下角托盘图标彻底退出，然后点「下一步」。';
  if (Why = '') and (Value(Info, 'ports') <> '') then
    Why := '端口被别的程序占着（' + Value(Info, 'ports') + '），多半是另一个代理软件。先退出它，然后点「下一步」。';
  if Why <> '' then
  begin
    Log('不能继续：' + Why);
    SuppressibleMsgBox(Why, mbError, MB_OK, IDOK);
    Result := False;
    Exit;
  end;
  if (KitDir <> '') and (CompareText(Dir, KitDir) <> 0) then
    if SuppressibleMsgBox('已经装在 ' + KitDir + '。换到新文件夹的话，原来的节点和配置不会跟过来。' + #13#10#13#10 + '还是要装到 ' + Dir + ' 吗？',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDYES) <> IDYES then
    begin
      WizardForm.DirEdit.Text := KitDir;
      Result := False;
      Exit;
    end;
  if (CompareText(Dir, KitDir) = 0) and Newer(KitVersion, '{#AppVersion}') then
    Result := SuppressibleMsgBox('现在装的是更新的 ' + KitVersion + '，这个安装包是 {#AppVersion}。要换回旧的吗？', mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpSelectDir) and not Inspected then
    Inspect;
  if CurPageID = NodesPage.ID then
    NodesChange(nil);
  if CurPageID = wpFinished then
  begin
    if Failure <> '' then
    begin
      WizardForm.FinishedHeadingLabel.Caption := '还差一步';
      WizardForm.FinishedLabel.Caption := '文件都放好了，但代理没有启动：' + #13#10#13#10 + Failure + #13#10#13#10 +
        '解决后再运行一次这个安装程序就行，不会丢东西。';
    end
    else if HasNodes then
      WizardForm.FinishedLabel.Caption := '以后开关代理、切国家，点右下角托盘里的 m 形图标就行。' + #13#10#13#10 + Notes
    else
      WizardForm.FinishedLabel.Caption := '还没有节点，所以先没接管网络，现在照常上网。' + #13#10#13#10 + '打开渡光面板，跟着三步填好就能用。' + #13#10#13#10 + Notes;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  HadPanel := FileExists(ExpandConstant('{app}\config\ui\index.html'));
  if FileExists(ExpandConstant('{app}\scripts\common.ps1')) then
  begin
    ExtractTemporaryFile('inspect.ps1');
    Exec(PowerShell, PSArgs(ExpandConstant('{tmp}\inspect.ps1'), '-Stop -Root "' + ExpandConstant('{app}') + '"'), '', SW_HIDE, ewWaitUntilTerminated, Code);
  end;
end;

function NeedPanel: Boolean;
begin
  Result := not HadPanel;
end;

function Installed: Boolean;
begin
  Result := Failure = '';
end;

procedure OnLine(const S: String; const Error, FirstLine: Boolean);
begin
  Log(S);
  if Pos('@@1', S) = 1 then
#ifdef Lite
    WizardForm.StatusLabel.Caption := '正在下载内核、面板和规则集，看网速，可能要几分钟…'
#else
    WizardForm.StatusLabel.Caption := '正在检查文件、生成配置…'
#endif
  else if Pos('@@2', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在写进你的节点…'
  else if Pos('@@3', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在保护你的配置…'
  else if Pos('@@4', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在安装并启动系统服务…';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Code, I: Integer;
  Res, NodesFile, More: String;
  Lines: TArrayOfString;
begin
  if CurStep <> ssPostInstall then Exit;
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Style := npbstMarquee;
  Res := ExpandConstant('{tmp}\result.txt');
  More := '-Action finish -Result "' + Res + '"';
  NodesFile := ExpandConstant('{param:NODES}');
  if Trim(Nodes.Text) <> '' then
  begin
    NodesFile := ExpandConstant('{tmp}\nodes.txt');
    SaveStringToFile(NodesFile, Utf8Encode(Nodes.Text), False);
  end;
  if NodesFile <> '' then
    More := More + ' -NodesFile "' + NodesFile + '"';
  if not ExecAndLogOutput(PowerShell, PSArgs(ExpandConstant('{app}\scripts\setup.ps1'), More), '', SW_HIDE, ewWaitUntilTerminated, Code, @OnLine) then
    Failure := '没能运行安装脚本（' + SysErrorMessage(Code) + '）。多半是安全软件拦的，把安装文件夹加进信任区再试';
  DeleteFile(ExpandConstant('{tmp}\nodes.txt'));
  if Failure = '' then
  begin
    LoadStringsFromFile(Res, Lines);
    HasNodes := Value(Lines, 'nodes') = '1';
    for I := 0 to GetArrayLength(Lines) - 1 do
      if Pos('note=', Lines[I]) = 1 then
        Notes := Notes + Copy(Lines[I], 6, MaxInt) + #13#10;
    if Value(Lines, 'ok') <> '1' then
    begin
      Failure := Value(Lines, 'error');
      if Failure = '' then Failure := '安装脚本中途停了（代码 ' + IntToStr(Code) + '）';
    end;
  end;
  // 托盘和助手用登录的那个用户的身份装，不带管理员权限。上一步没成也装，好打开面板看原因
  WizardForm.StatusLabel.Caption := '正在启动托盘…';
  ExecAsOriginalUser(PowerShell, PSArgs(ExpandConstant('{app}\scripts\setup.ps1'), '-Action user'), '', SW_HIDE, ewWaitUntilTerminated, Code);
  WizardForm.ProgressGauge.Style := npbstNormal;
  if Failure <> '' then
    Log('没有装完：' + Failure);
end;

// 静默安装时，收尾没成也要让调用的人知道
function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if Failure <> '' then
    Result := 20;
end;

// ---------- 卸载 ----------

var
  Purge: Boolean;

function HasParam(const Name: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), Name) = 0 then
      Result := True;
end;

procedure Remove(const Rel: String);
begin
  DelTree(ExpandConstant('{app}\') + Rel, True, True, True);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Code: Integer;
  More: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    Purge := HasParam('/PURGE');
    if not UninstallSilent then
      Purge := MsgBox('要留着节点、配置和用量记录吗？以后重装可以直接接着用。' + #13#10#13#10 + '点「是」留着，点「否」全部删掉。',
        mbConfirmation, MB_YESNO) = IDNO;
    UninstallProgressForm.StatusLabel.Caption := '正在停下代理、还原系统设置…';
    More := '-Action uninstall';
    if Purge then More := More + ' -Purge';
    Exec(PowerShell, PSArgs(ExpandConstant('{app}\scripts\setup.ps1'), More), '', SW_HIDE, ewWaitUntilTerminated, Code);
  end;
  if CurUninstallStep = usPostUninstall then
  begin
    // 热更新换上的、运行时生成的文件不在安装记录里，按套件自己的文件夹逐个清掉；别的东西一概不碰
    Remove('bin'); Remove('scripts'); Remove('tray'); Remove('logs'); Remove('backup'); Remove('docs');
    Remove('assets'); Remove('kit'); Remove('macos'); Remove('setup'); Remove('tests');
    Remove('config\ui'); Remove('config\ruleset'); Remove('config\dns');
    if Purge then
    begin
      Remove('config');
      Remove('data');
    end
    else
    begin
      DelTree(ExpandConstant('{app}\config\*.db'), False, True, False);
      DelTree(ExpandConstant('{app}\config\*.template.yaml'), False, True, False);
      DelTree(ExpandConstant('{app}\config\private\*.example.yaml'), False, True, False);
    end;
    DelTree(ExpandConstant('{app}\*.cmd'), False, True, False);
    DelTree(ExpandConstant('{app}\*.md'), False, True, False);
    DelTree(ExpandConstant('{app}\doctor-report-*.txt'), False, True, False);
    DeleteFile(ExpandConstant('{app}\VERSION'));
    DeleteFile(ExpandConstant('{app}\.welcome'));
    RemoveDir(ExpandConstant('{app}\config'));
    RemoveDir(ExpandConstant('{app}'));
  end;
end;
