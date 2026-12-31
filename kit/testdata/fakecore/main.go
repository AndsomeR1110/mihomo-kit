// 自动测试用的假内核：认 -v、-t、-d，起一个和真内核一样回话的本机接口。version 和 mode 编译时填。
package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var version, mode string

func main() {
	args := map[string]string{}
	for i := 1; i < len(os.Args); i++ {
		if strings.HasPrefix(os.Args[i], "-") && i+1 < len(os.Args) && !strings.HasPrefix(os.Args[i+1], "-") {
			args[os.Args[i]] = os.Args[i+1]
			i++
		} else {
			args[os.Args[i]] = ""
		}
	}
	if _, ok := args["-v"]; ok {
		if mode == "norun" {
			os.Exit(3)
		}
		fmt.Printf("Mihomo Meta v%s test amd64 with go1.0\n", version)
		return
	}
	dir := args["-d"]
	file := args["-f"]
	if file == "" {
		file = filepath.Join(dir, "config.yaml")
	}
	b, err := os.ReadFile(file)
	if err != nil {
		fmt.Println(`level=error msg="no config"`)
		os.Exit(1)
	}
	if _, ok := args["-t"]; ok {
		if mode == "strict" {
			fmt.Println(`level=error msg="proxy group[0]: unsupported field https://sub.example/SECRET"`)
			os.Exit(1)
		}
		fmt.Println("configuration file test is successful")
		return
	}
	switch mode {
	case "crash":
		os.Exit(2)
	case "hang":
		time.Sleep(time.Hour)
	case "flap": // 起来一下又崩
		go func() { time.Sleep(700 * time.Millisecond); os.Exit(2) }()
	}
	addr := regexp.MustCompile(`external-controller: (\S+)`).FindStringSubmatch(string(b))[1]
	tun := strings.Contains(string(b), "enable: true") && mode != "notun"
	reply := func(v any) http.HandlerFunc {
		return func(w http.ResponseWriter, _ *http.Request) { _ = json.NewEncoder(w).Encode(v) }
	}
	http.HandleFunc("/version", reply(map[string]any{"meta": true, "version": "v" + version}))
	http.HandleFunc("/configs", reply(map[string]any{"mode": "rule", "tun": map[string]bool{"enable": tun}}))
	fmt.Println(http.ListenAndServe(addr, nil))
	os.Exit(1)
}
