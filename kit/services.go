package main

import (
	"net/netip"
	"sort"
	"strings"
)

// 流量归到哪个网站 / 应用、哪一类。名字和归类跟面板项目（node-console 的 server/category.go）一致，两边看到的叫法一样。
// 同一张表还用来给单个服务指定出口，所以「看到的」和「改的」是同一批域名。

type service struct {
	Key, Label, Cat string
	Suffixes        []string
}

type category struct {
	Key, Label string
	Suffixes   []string // 没有单独列成服务的域名
}

var services = []service{
	{"gemini", "Gemini / Google AI", "ai", []string{"gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com", "cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com", "aisandbox-pa.googleapis.com", "deepmind.google", "notebooklm.google.com", "makersuite.google.com", "labs.google"}},
	{"chatgpt", "ChatGPT / GPT", "ai", []string{"chatgpt.com", "openai.com", "oaiusercontent.com", "oaistatic.com"}},
	{"claude", "Claude", "ai", []string{"claude.ai", "claude.com", "anthropic.com"}},
	{"deepseek", "DeepSeek", "ai", []string{"deepseek.com"}},
	{"grok", "Grok (xAI)", "ai", []string{"grok.com", "x.ai"}},
	{"cursor", "Cursor", "ai", []string{"cursor.sh", "cursor.com"}},
	{"copilot", "GitHub Copilot", "ai", []string{"githubcopilot.com", "copilot.microsoft.com"}},
	{"perplexity", "Perplexity", "ai", []string{"perplexity.ai"}},
	{"openrouter", "OpenRouter", "ai", []string{"openrouter.ai"}},
	{"huggingface", "Hugging Face", "ai", []string{"huggingface.co", "hf.co"}},
	{"modelscope", "ModelScope 魔搭", "ai", []string{"modelscope.cn"}},
	{"pytorch", "PyTorch", "ai", []string{"pytorch.org"}},
	{"poe", "Poe", "ai", []string{"poe.com"}},
	{"midjourney", "Midjourney", "ai", []string{"midjourney.com"}},
	{"mistral", "Mistral AI", "ai", []string{"mistral.ai"}},
	{"groq", "Groq", "ai", []string{"groq.com"}},
	{"cline", "Cline", "ai", []string{"cline.bot"}},
	{"windsurf", "Windsurf / Codeium", "ai", []string{"windsurf.com", "codeium.com"}},
	{"youtube", "YouTube", "video", []string{"youtube.com", "googlevideo.com", "ytimg.com", "youtu.be", "youtube-nocookie.com", "youtubei.googleapis.com", "ggpht.com"}},
	{"bilibili", "哔哩哔哩", "video", []string{"bilibili.com", "bilivideo.com", "hdslb.com", "biliapi.net", "biliapi.com", "b23.tv", "acgvideo.com"}},
	{"netflix", "Netflix", "video", []string{"netflix.com", "nflxvideo.net", "nflximg.net", "nflxso.net"}},
	{"tiktok", "TikTok", "video", []string{"tiktok.com", "tiktokcdn.com", "tiktokv.com", "byteoversea.com", "ibyteimg.com"}},
	{"twitch", "Twitch", "video", []string{"twitch.tv", "ttvnw.net", "jtvnw.net"}},
	{"spotify", "Spotify", "video", []string{"spotify.com", "scdn.co", "spotifycdn.com"}},
	{"disney", "Disney+", "video", []string{"disneyplus.com", "dssott.com", "bamgrid.com"}},
	{"primevideo", "Prime Video", "video", []string{"primevideo.com", "aiv-cdn.net"}},
	{"vimeo", "Vimeo", "video", []string{"vimeo.com", "vimeocdn.com"}},
	{"niconico", "Niconico", "video", []string{"nicovideo.jp", "dmc.nico"}},
	{"google", "Google", "web", []string{"google.com", "google.com.hk", "google.co.jp", "googleapis.com", "gstatic.com", "googleusercontent.com", "dl.google.com", "gvt1.com", "gvt2.com", "gmail.com", "drive.google.com", "play.googleapis.com", "doubleclick.net", "googlesyndication.com", "googletagmanager.com", "google-analytics.com"}},
	{"apple", "Apple / iCloud", "web", []string{"apple.com", "icloud.com", "icloud-content.com", "cdn-apple.com", "mzstatic.com"}},
	{"microsoft", "Microsoft / VS Code", "web", []string{"microsoft.com", "live.com", "office.com", "office.net", "msn.com", "bing.com", "outlook.com", "onedrive.live.com", "1drv.com", "sharepoint.com", "windowsupdate.com", "visualstudio.com", "vscode-cdn.net", "vsassets.io", "sfx.ms"}},
	{"wikipedia", "Wikipedia", "web", []string{"wikipedia.org", "wikimedia.org"}},
	{"notion", "Notion", "web", []string{"notion.so", "notion.site"}},
	{"amazon", "Amazon / AWS", "web", []string{"amazon.com", "media-amazon.com", "amazonaws.com", "cloudfront.net"}},
	{"x", "X / Twitter", "social", []string{"x.com", "twitter.com", "twimg.com", "t.co", "pscp.tv"}},
	{"telegram", "Telegram", "social", []string{"telegram.org", "t.me", "telegram.me", "tdesktop.com", "telesco.pe"}},
	{"discord", "Discord", "social", []string{"discord.com", "discord.gg", "discordapp.com", "discordapp.net"}},
	{"reddit", "Reddit", "social", []string{"reddit.com", "redd.it", "redditmedia.com", "redditstatic.com"}},
	{"instagram", "Instagram", "social", []string{"instagram.com", "cdninstagram.com"}},
	{"facebook", "Facebook / Meta", "social", []string{"facebook.com", "fbcdn.net", "fb.com", "messenger.com", "threads.net"}},
	{"whatsapp", "WhatsApp", "social", []string{"whatsapp.com", "whatsapp.net"}},
	{"line", "LINE", "social", []string{"line.me", "line-scdn.net"}},
	{"linkedin", "LinkedIn", "social", []string{"linkedin.com", "licdn.com"}},
	{"pinterest", "Pinterest", "social", []string{"pinterest.com", "pinimg.com"}},
	{"medium", "Medium", "social", []string{"medium.com"}},
	{"github", "GitHub", "dev", []string{"github.com", "githubusercontent.com", "githubassets.com", "ghcr.io"}},
	{"pypi", "PyPI", "dev", []string{"pypi.org", "pythonhosted.org"}},
	{"npm", "npm", "dev", []string{"npmjs.org", "npmjs.com", "yarnpkg.com"}},
	{"docker", "Docker", "dev", []string{"docker.io", "docker.com"}},
	{"cloudflare", "Cloudflare", "dev", []string{"cloudflare.com", "cloudflare.net", "workers.dev", "pages.dev"}},
	{"vercel", "Vercel", "dev", []string{"vercel.com", "vercel.app"}},
	{"jetbrains", "JetBrains", "dev", []string{"jetbrains.com"}},
	{"stackoverflow", "Stack Overflow", "dev", []string{"stackoverflow.com", "sstatic.net"}},
	{"aliyun", "阿里云", "dev", []string{"aliyun.com", "aliyuncs.com"}},
	{"golang", "Go", "dev", []string{"golang.org", "go.dev"}},
	{"linux", "Linux 镜像源", "dev", []string{"ubuntu.com", "debian.org", "archlinux.org"}},
	{"steam", "Steam", "game", []string{"steampowered.com", "steamcommunity.com", "steamstatic.com", "steamcontent.com", "steamserver.net"}},
	{"hoyoverse", "米哈游 / HoYoverse", "game", []string{"mihoyo.com", "hoyoverse.com", "hoyolab.com"}},
	{"epic", "Epic Games", "game", []string{"epicgames.com", "unrealengine.com"}},
	{"roblox", "Roblox", "game", []string{"roblox.com", "rbxcdn.com"}},
	{"riot", "Riot Games", "game", []string{"riotgames.com", "leagueoflegends.com"}},
	{"blizzard", "暴雪 / Battle.net", "game", []string{"blizzard.com", "battle.net"}},
	{"minecraft", "Minecraft", "game", []string{"minecraft.net", "mojang.com"}},
	{"dropbox", "Dropbox", "update", []string{"dropbox.com", "dropboxusercontent.com"}},
	{"mega", "MEGA", "update", []string{"mega.nz", "mega.co.nz"}},
}

var categories = []category{
	{"ai", "AI", []string{"character.ai", "replicate.com", "stability.ai", "suno.com", "runwayml.com", "together.ai", "fireworks.ai", "ollama.com"}},
	{"video", "视频", []string{"hulu.com", "hbomax.com", "max.com", "dazn.com", "crunchyroll.com", "abema.tv", "kick.com"}},
	{"web", "搜索与常用网站", []string{"duckduckgo.com", "yahoo.com", "proton.me", "akamaized.net", "fastly.net"}},
	{"social", "社交", []string{"tumblr.com", "signal.org", "snapchat.com", "quora.com"}},
	{"dev", "开发", []string{"gitlab.com", "bitbucket.org", "crates.io", "rust-lang.org", "maven.org", "gradle.org", "jsdelivr.net", "unpkg.com", "netlify.app", "azure.com", "homebrew.sh", "anaconda.org", "kaggle.com"}},
	{"game", "游戏", []string{"playstation.com", "playstation.net", "xboxlive.com", "xbox.com", "nintendo.net", "nintendo.com", "ea.com", "origin.com", "ubisoft.com"}},
	{"update", "下载与更新", []string{"archive.org", "sourceforge.net"}},
	{"ip", "IP 直连", nil},
	{"other", "其他", nil},
}

type suffixHit struct{ suffix, key string }

var (
	serviceByKey  = map[string]*service{}
	categoryByKey = map[string]*category{}
	serviceHits   []suffixHit
	categoryHits  []suffixHit
)

func init() {
	for i := range services {
		s := &services[i]
		serviceByKey[s.Key] = s
		for _, x := range s.Suffixes {
			serviceHits = append(serviceHits, suffixHit{x, s.Key})
		}
	}
	for i := range categories {
		c := &categories[i]
		categoryByKey[c.Key] = c
		for _, x := range c.Suffixes {
			categoryHits = append(categoryHits, suffixHit{x, c.Key})
		}
	}
	// 最长的后缀优先：gemini.google.com 归 Gemini 而不是 Google
	for _, l := range [][]suffixHit{serviceHits, categoryHits} {
		sort.SliceStable(l, func(i, j int) bool { return len(l[i].suffix) > len(l[j].suffix) })
	}
}

func hitSuffix(list []suffixHit, host string) string {
	for _, h := range list {
		if host == h.suffix || (len(host) > len(h.suffix) && host[len(host)-len(h.suffix)-1] == '.' && strings.HasSuffix(host, h.suffix)) {
			return h.key
		}
	}
	return ""
}

// identify：host 属于哪个服务。认不出服务的用 "cat:<类>"，纯 IP 用 "cat:ip"
func identify(host string) string {
	h := strings.TrimSuffix(strings.ToLower(host), ".")
	if h == "" {
		return "cat:other"
	}
	if _, err := netip.ParseAddr(h); err == nil {
		return "cat:ip"
	}
	if k := hitSuffix(serviceHits, h); k != "" {
		return k
	}
	if k := hitSuffix(categoryHits, h); k != "" {
		return "cat:" + k
	}
	return "cat:other"
}

const untracked = "_short" // 两次采样之间就开始又结束的连接：总量知道，去向不知道

func serviceLabel(key string) (label, cat string) {
	if s := serviceByKey[key]; s != nil {
		return s.Label, s.Cat
	}
	if key == untracked {
		return "短连接（来不及细分）", "other"
	}
	if c := categoryByKey[strings.TrimPrefix(key, "cat:")]; c != nil {
		if c.Key == "other" || c.Key == "ip" {
			return map[string]string{"other": "其他网站", "ip": "只有 IP 的连接"}[c.Key], c.Key
		}
		return "其他" + c.Label, c.Key
	}
	return "其他网站", "other"
}

var twoPartSuffixes = map[string]bool{
	"com.cn": true, "net.cn": true, "org.cn": true, "gov.cn": true, "edu.cn": true, "com.hk": true, "com.tw": true, "org.tw": true, "edu.tw": true,
	"co.jp": true, "ne.jp": true, "or.jp": true, "ac.jp": true, "co.uk": true, "org.uk": true, "ac.uk": true, "gov.uk": true,
	"com.au": true, "com.sg": true, "co.kr": true, "com.br": true, "com.my": true,
}

// mainDomain：只记主域名（a.b.example.com → example.com），具体打开了哪个子域名不留
func mainDomain(host string) string {
	h := strings.TrimSuffix(strings.ToLower(host), ".")
	if _, err := netip.ParseAddr(h); err == nil {
		return h
	}
	p := strings.Split(h, ".")
	if len(p) <= 2 {
		return h
	}
	last2 := p[len(p)-2] + "." + p[len(p)-1]
	if twoPartSuffixes[last2] {
		return p[len(p)-3] + "." + last2
	}
	return last2
}
