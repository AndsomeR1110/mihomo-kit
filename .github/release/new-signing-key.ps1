# 生成一把新的更新签名私钥（32 字节随机数，64 位十六进制），放进剪贴板，不写文件。用法见 docs\RELEASE.md
$b = New-Object byte[] 32
$r = [Security.Cryptography.RandomNumberGenerator]::Create()
try { $r.GetBytes($b) } finally { $r.Dispose() }
Set-Clipboard (-join ($b | ForEach-Object { $_.ToString('x2') }))
Write-Host '私钥已放进剪贴板。先存一份到密码管理器，再粘贴到 GitHub 的 KIT_SIGNING_KEY。' -ForegroundColor Green
