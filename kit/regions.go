package main

import (
	"regexp"
	"strings"
)

// 节点属于哪个国家 / 地区：看名字里的国旗、中英文地名、城市和代码
type region struct {
	Code, Label string
	pattern     string // 除国旗和「代码」以外的写法
	re          *regexp.Regexp
}

var regions = []region{
	{Code: "HK", Label: "香港", pattern: `港|hong ?kong`},
	{Code: "TW", Label: "台湾", pattern: `台湾|台灣|台北|新北|taiwan|taipei`},
	{Code: "MO", Label: "澳门", pattern: `澳门|澳門|macao|macau`},
	{Code: "JP", Label: "日本", pattern: `日本|东京|東京|大阪|japan|tokyo|osaka`},
	{Code: "KR", Label: "韩国", pattern: `韩国|韓國|首尔|首爾|korea|seoul`},
	{Code: "SG", Label: "新加坡", pattern: `新加坡|狮城|獅城|singapore`},
	{Code: "US", Label: "美国", pattern: `美国|美國|洛杉矶|洛杉磯|圣何塞|聖何塞|硅谷|西雅图|西雅圖|纽约|紐約|芝加哥|达拉斯|united ?states|\bUSA\b|los ?angeles|san ?jose|seattle|new ?york|silicon ?valley`},
	{Code: "CA", Label: "加拿大", pattern: `加拿大|多伦多|温哥华|canada|toronto|vancouver`},
	{Code: "GB", Label: "英国", pattern: `英国|英國|伦敦|倫敦|united ?kingdom|britain|london|\bUK\b`},
	{Code: "DE", Label: "德国", pattern: `德国|德國|法兰克福|法蘭克福|germany|frankfurt`},
	{Code: "FR", Label: "法国", pattern: `法国|法國|巴黎|france|paris`},
	{Code: "NL", Label: "荷兰", pattern: `荷兰|荷蘭|阿姆斯特丹|netherlands|amsterdam`},
	{Code: "CH", Label: "瑞士", pattern: `瑞士|苏黎世|switzerland|zurich`},
	{Code: "SE", Label: "瑞典", pattern: `瑞典|sweden|stockholm`},
	{Code: "IT", Label: "意大利", pattern: `意大利|米兰|italy|milan`},
	{Code: "ES", Label: "西班牙", pattern: `西班牙|spain|madrid`},
	{Code: "PL", Label: "波兰", pattern: `波兰|poland|warsaw`},
	{Code: "RU", Label: "俄罗斯", pattern: `俄罗斯|俄羅斯|莫斯科|russia|moscow`},
	{Code: "UA", Label: "乌克兰", pattern: `乌克兰|ukraine`},
	{Code: "TR", Label: "土耳其", pattern: `土耳其|伊斯坦布尔|turkey|türkiye|istanbul`},
	{Code: "AE", Label: "阿联酋", pattern: `阿联酋|迪拜|dubai|emirates`},
	{Code: "IL", Label: "以色列", pattern: `以色列|israel`},
	{Code: "IN", Label: "印度", pattern: `印度(?:[^尼]|$)|india(?:[^n]|$)|mumbai`},
	{Code: "ID", Label: "印尼", pattern: `印尼|印度尼西亚|indonesia|jakarta`},
	{Code: "MY", Label: "马来西亚", pattern: `马来|馬來|吉隆坡|malaysia`},
	{Code: "TH", Label: "泰国", pattern: `泰国|泰國|曼谷|thailand|bangkok`},
	{Code: "VN", Label: "越南", pattern: `越南|vietnam`},
	{Code: "PH", Label: "菲律宾", pattern: `菲律宾|菲律賓|philippines|manila`},
	{Code: "AU", Label: "澳大利亚", pattern: `澳大利亚|澳洲|悉尼|australia|sydney`},
	{Code: "NZ", Label: "新西兰", pattern: `新西兰|new ?zealand`},
	{Code: "BR", Label: "巴西", pattern: `巴西|圣保罗|brazil`},
	{Code: "AR", Label: "阿根廷", pattern: `阿根廷|argentina`},
	{Code: "CL", Label: "智利", pattern: `智利|chile`},
	{Code: "ZA", Label: "南非", pattern: `南非|south ?africa`},
	{Code: "CN", Label: "中国大陆", pattern: `回国|中国|上海|北京|广州|深圳`},
}

func flagOf(code string) string {
	return string([]rune{rune(code[0]) - 'A' + 0x1F1E6, rune(code[1]) - 'A' + 0x1F1E6})
}

// regionPattern 是能直接写进内核配置 filter 的正则：国旗、地名，或独立的两位代码（HK-01、US 2、[JP]）。
// 代码要求大写、两边不是字母，免得把 "Plus" 里的 us 当成美国。
func (r region) regionPattern() string {
	return `(?i:` + flagOf(r.Code) + `|` + r.pattern + `)|(?:^|[^A-Za-z0-9])` + r.Code + `(?:[^A-Za-z]|$)`
}

func init() {
	for i := range regions {
		regions[i].re = regexp.MustCompile(regions[i].regionPattern())
	}
}

// regionOf 返回地区代码，认不出返回空。先认国旗：名字写「香港中转 🇯🇵」的，出口是日本
func regionOf(name string) string {
	for _, r := range regions {
		if strings.Contains(name, flagOf(r.Code)) {
			return r.Code
		}
	}
	best, at := "", len(name)+1
	for _, r := range regions {
		if m := r.re.FindStringIndex(name); m != nil && m[0] < at {
			best, at = r.Code, m[0]
		}
	}
	return best
}

func regionLabel(code string) string {
	for _, r := range regions {
		if r.Code == code {
			return r.Label
		}
	}
	return ""
}
