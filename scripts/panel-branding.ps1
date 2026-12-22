# 面板（zashboard）的套件外观：zashboard 本身支持「自定义主题」（设置 → 外观 → 自定义主题，存在浏览器 localStorage 里），
# 这里用它官方的设置键预置两套和图标同色系的主题（浅色 mihomo-kit / 深色 mihomo-kit-dark），中文系统默认中文界面，
# 再把页签图标换成套件图标、标题改成「mihomo 面板」。不改 zashboard 的程序文件，只在 index.html 里多加载一个小脚本。
# 只在这台浏览器第一次打开时写（或预置版本号变了时补上主题）；你在面板里改过的主题 / 语言都保留。
# 由 prepare 与 update-panel 在放好 config\ui 之后调用；macOS 版（common.sh 的 brand_panel）从本文件里取同一段脚本。

# >>> kit-preset.js >>>
$PanelPresetJs = @'
// mihomo-kit：第一次打开面板时套用套件的主题和语言（zashboard 官方设置键），之后你在面板里改的都保留
(function () {
  var VERSION = '2';
  try {
    var ls = window.localStorage;
    if (ls.getItem('mihomo-kit/preset') === VERSION) return;
    var base = { '--border': '1px', '--depth': '0', '--noise': '0', '--radius-box': '1rem', '--radius-field': '0.6rem',
                 '--radius-selector': '1rem', '--size-field': '0.25rem', '--size-selector': '0.25rem', 'default': false, 'prefersdark': false };
    function theme(name, scheme, c) {
      var t = { name: name, id: 'mihomo-kit-' + scheme, 'color-scheme': scheme }, k;
      for (k in base) t[k] = base[k];
      for (k in c) t['--color-' + k] = c[k];
      return t;
    }
    var light = theme('mihomo-kit', 'light', {
      'base-100': '#ffffff', 'base-200': '#f3f4f6', 'base-300': '#e2e4e9', 'base-content': '#17181c',
      'primary': '#2e48f0', 'primary-content': '#ffffff', 'secondary': '#ffc23d', 'secondary-content': '#2b1d00',
      'accent': '#2b45e6', 'accent-content': '#ffffff', 'neutral': '#26282e', 'neutral-content': '#f1f2f4',
      'info': '#2e48f0', 'info-content': '#ffffff', 'success': '#117a57', 'success-content': '#ffffff',
      'warning': '#985900', 'warning-content': '#ffffff', 'error': '#c9372d', 'error-content': '#ffffff' });
    var dark = theme('mihomo-kit-dark', 'dark', {
      'base-100': '#1d1e22', 'base-200': '#27292e', 'base-300': '#383b43', 'base-content': '#f1f2f4',
      'primary': '#8098ff', 'primary-content': '#0d1238', 'secondary': '#ffc23d', 'secondary-content': '#2b1d00',
      'accent': '#93a6ff', 'accent-content': '#10143a', 'neutral': '#141518', 'neutral-content': '#d5d8df',
      'info': '#93a6ff', 'info-content': '#10143a', 'success': '#4cc38a', 'success-content': '#06281a',
      'warning': '#f5b544', 'warning-content': '#2e1d00', 'error': '#ff7f75', 'error-content': '#3b0703' });
    var list = [];
    try { list = JSON.parse(ls.getItem('config/custom-themes') || '[]') || []; } catch (e) { list = []; }
    list = list.filter(function (t) { return t && t.name !== 'mihomo-kit' && t.name !== 'mihomo-kit-dark'; });
    ls.setItem('config/custom-themes', JSON.stringify(list.concat([light, dark])));
    if (ls.getItem('mihomo-kit/preset') === null) {
      if (ls.getItem('config/default-theme') === null) ls.setItem('config/default-theme', 'mihomo-kit');
      if (ls.getItem('config/dark-theme') === null) ls.setItem('config/dark-theme', 'mihomo-kit-dark');
      var lang = String(navigator.language || '');
      if (ls.getItem('config/language') === null && /^zh/i.test(lang)) {
        ls.setItem('config/language', /^zh-(tw|hk|mo|hant)/i.test(lang) ? 'zh-TW' : 'zh-CN');
      }
    }
    ls.setItem('mihomo-kit/preset', VERSION);
  } catch (e) { /* 隐私模式等读写不了 localStorage：用 zashboard 默认外观 */ }
})();
'@
# <<< kit-preset.js <<<

$PanelTitle = 'mihomo 面板'

# 给 index.html 加上预置脚本和标题（重复调用结果不变）
function Set-PanelIndexBranding([string]$Html) {
    $out = $Html
    if ($out -notmatch 'kit-preset\.js') {
        $tag = '<script src="./kit-preset.js"></script>'
        $m = [regex]::Match($out, '(?i)<meta\s+charset="?utf-8"?\s*/?>')
        if ($m.Success) { $out = $out.Insert($m.Index + $m.Length, "`n    " + $tag) }
        else {
            $h = [regex]::Match($out, '(?i)<head[^>]*>')
            if (-not $h.Success) { return $Html }
            $out = $out.Insert($h.Index + $h.Length, "`n    " + $tag)
        }
    }
    $out = [regex]::Replace($out, '(?i)<title>[^<]*</title>', "<title>$PanelTitle</title>")
    return $out
}

# 把套件外观放进面板目录；目录里没有 index.html 时什么都不做。返回是否改了
function Set-PanelBranding([string]$UiDir) {
    $idx = Join-Path $UiDir 'index.html'
    if (-not (Test-Path -LiteralPath $idx -PathType Leaf)) { return $false }
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $UiDir 'kit-preset.js'), $PanelPresetJs.Replace("`r`n", "`n") + "`n", $utf8)
    $html = [IO.File]::ReadAllText($idx, [Text.Encoding]::UTF8)
    $new = Set-PanelIndexBranding $html
    if ($new -cne $html) { [IO.File]::WriteAllText($idx, $new, $utf8) }
    # 页签图标：换成套件图标（深浅色都用同一个，图标本身是彩色的）
    $svg = Join-Path $Root 'panel-icon.svg'
    $ico = Join-Path $Root 'panel-icon.ico'
    if (Test-Path -LiteralPath $svg) {
        foreach ($n in @('favicon.svg', 'favicon-dark.svg')) { Copy-Item -LiteralPath $svg -Destination (Join-Path $UiDir $n) -Force }
    }
    if (Test-Path -LiteralPath $ico) { Copy-Item -LiteralPath $ico -Destination (Join-Path $UiDir 'favicon.ico') -Force }
    return $true
}
