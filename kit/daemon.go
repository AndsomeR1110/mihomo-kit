package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

// 命令行、换装进程和正在运行的助手之间的来往

var errNoDaemon = errors.New("助手没在运行")

var localHTTP = &http.Client{Transport: &http.Transport{}} // 不走代理

func findDaemon(p Paths) (Endpoint, error) {
	var e Endpoint
	if readJSONFile(p.EndpointFile(), &e) != nil || e.Port == 0 {
		return e, errNoDaemon
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", e.base()+"/api/health", nil)
	resp, err := localHTTP.Do(req)
	if err != nil {
		return e, errNoDaemon
	}
	defer resp.Body.Close()
	var h struct {
		App, Version string
		PID          int
	}
	// PID 要对得上：端口可能已经换成别的套件的助手
	if json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&h) != nil || h.App != "mihomo-kit" || h.PID != e.PID {
		return e, errNoDaemon
	}
	e.Version = h.Version
	return e, nil
}

// ensureDaemon：没在运行就启动它
func ensureDaemon(p Paths) (Endpoint, error) {
	if e, err := findDaemon(p); err == nil {
		return e, nil
	}
	if err := startDaemon(p); err != nil {
		return Endpoint{}, fmt.Errorf("启动助手没成功：%w", err)
	}
	for i := 0; i < 50; i++ {
		if e, err := findDaemon(p); err == nil {
			return e, nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return Endpoint{}, errors.New("助手没有起来，日志在 logs/helper.log")
}

func stopDaemon(p Paths) {
	e, err := findDaemon(p)
	if err != nil {
		return
	}
	_, _ = callDaemon(p, e, 5*time.Second, "POST", "/api/shutdown", nil)
	for i := 0; i < 50; i++ {
		// 助手正常退出时最后一件事就是删掉 endpoint.json
		var now Endpoint
		if !processAlive(e.PID) || readJSONFile(p.EndpointFile(), &now) != nil || now.PID != e.PID {
			time.Sleep(200 * time.Millisecond)
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	if proc, err := os.FindProcess(e.PID); err == nil {
		_ = proc.Kill()
		time.Sleep(300 * time.Millisecond)
	}
}

// callDaemon 调一次助手的接口，返回回包原文
func callDaemon(p Paths, e Endpoint, timeout time.Duration, method, path string, body any) (json.RawMessage, error) {
	tok, err := os.ReadFile(p.TokenFile())
	if err != nil {
		return nil, fmt.Errorf("读不到接口钥匙 %s：%w", p.TokenFile(), err)
	}
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		rd = bytes.NewReader(b)
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, method, e.base()+path, rd)
	if err != nil {
		return nil, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	who := os.Getenv("KIT_CLIENT") // Agent 可以在这里报自己的名字，改动记录里就看得出是谁改的
	if who == "" {
		who = "cli"
	}
	req.Header.Set("X-Kit-Client", url.PathEscape(who))
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(tok)))
	resp, err := localHTTP.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode >= 300 {
		var er struct{ Error apiError }
		if json.Unmarshal(b, &er) == nil && er.Error.Msg != "" {
			er.Error.Status = resp.StatusCode
			return nil, &er.Error
		}
		return nil, fmt.Errorf("助手返回 %d", resp.StatusCode)
	}
	return b, nil
}
