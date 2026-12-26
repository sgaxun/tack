package main

import (
	"context"
	"fmt"
	"log"
	"os"
	"time"

	"github.com/egoist/mygo"

	"tack/internal/battery"
	"tack/internal/updater"
)

func (a *app) setAutoCheckUpdate(enabled bool) {
	a.mu.Lock()
	v := enabled
	a.cfg.AutoCheckUpdate = &v
	a.mu.Unlock()
	a.save()
}

func (a *app) syncUpdateUI() {
	a.updateMu.Lock()
	st := a.updateState
	a.updateMu.Unlock()

	a.mu.Lock()
	win := a.settingsWin
	syncFn := a.settingsUpdateSync
	a.mu.Unlock()

	if win != nil && syncFn != nil {
		win.Update(func() {
			syncFn(st)
		})
	}
	mygo.RunOnMain(a.update)
}

func (a *app) startUpdateCheck() {
	a.updateMu.Lock()
	if a.updateState.checking || a.updateState.installing {
		a.updateMu.Unlock()
		return
	}
	a.updateState.checking = true
	a.updateState.status = "正在检查更新…"
	a.updateMu.Unlock()
	a.syncUpdateUI()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()

		res, err := updater.CheckLatest(ctx, updater.DefaultRepo, appVersion)
		a.updateMu.Lock()
		a.updateState.checking = false
		if err != nil {
			a.updateState.status = "检查更新失败：" + err.Error()
		} else if res == nil || !res.Available || res.Release == nil {
			a.updateState.release = nil
			a.updateState.status = fmt.Sprintf("当前已是最新版本（v%s）", appVersion)
		} else {
			a.updateState.release = res.Release
			a.updateState.status = fmt.Sprintf("发现新版本 v%s", res.Release.Version)
		}
		a.updateMu.Unlock()
		a.syncUpdateUI()
	}()
}

func (a *app) startUpdateInstall() {
	a.updateMu.Lock()
	if a.updateState.installing || a.updateState.checking || a.updateState.release == nil {
		a.updateMu.Unlock()
		return
	}
	rel := *a.updateState.release
	a.updateState.installing = true
	a.updateState.status = "正在下载 0%…"
	a.updateMu.Unlock()
	a.syncUpdateUI()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 180*time.Second)
		defer cancel()

		lastPct := -1
		var lastReport time.Time
		staged, tmpDir, err := updater.DownloadAndStage(ctx, &rel, func(downloaded, total int64) {
			var status string
			if total > 0 {
				if downloaded >= total {
					status = "正在校验签名并安装…"
				} else {
					pct := int(downloaded * 100 / total)
					if pct == lastPct && time.Since(lastReport) < 200*time.Millisecond {
						return
					}
					lastPct = pct
					lastReport = time.Now()
					status = fmt.Sprintf("正在下载 %d%%…", pct)
				}
			} else {
				if time.Since(lastReport) < 250*time.Millisecond && downloaded > 0 {
					return
				}
				lastReport = time.Now()
				status = "正在下载…"
			}
			a.updateMu.Lock()
			changed := a.updateState.status != status
			a.updateState.status = status
			a.updateMu.Unlock()
			if changed {
				a.syncUpdateUI()
			}
		})
		if err != nil {
			a.updateMu.Lock()
			a.updateState.installing = false
			a.updateState.status = "更新失败：" + err.Error()
			a.updateMu.Unlock()
			a.syncUpdateUI()
			return
		}

		a.updateMu.Lock()
		a.updateState.status = "正在校验签名并安装…"
		a.updateMu.Unlock()
		a.syncUpdateUI()

		if err := updater.LaunchReplaceAndRestart(staged, updater.TargetAppBundlePath(), tmpDir, os.Getpid()); err != nil {
			_ = os.RemoveAll(tmpDir)
			a.updateMu.Lock()
			a.updateState.installing = false
			a.updateState.status = "启动安装程序失败：" + err.Error()
			a.updateMu.Unlock()
			a.syncUpdateUI()
			return
		}
		mygo.App.Quit()
	}()
}

func handleCLIArgs(args []string) {
	for _, arg := range args {
		switch arg {
		case "--version":
			fmt.Println(appVersion)
			os.Exit(0)
		case "--self-update-now":
			runSelfUpdateNow()
			os.Exit(0)
		case "--smc-daemon":
			if err := battery.RunSMCDaemon(); err != nil {
				log.Fatal(err)
			}
			os.Exit(0)
		case "--ocr-worker":
			os.Exit(runOCRWorker())
		}
	}
}

func runSelfUpdateNow() {
	checkCtx, checkCancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer checkCancel()

	res, err := updater.CheckLatest(checkCtx, updater.DefaultRepo, appVersion)
	if err != nil {
		fmt.Fprintf(os.Stderr, "检查更新失败: %v\n", err)
		os.Exit(1)
	}
	if res == nil || !res.Available || res.Release == nil {
		fmt.Printf("当前已是最新版本 v%s\n", appVersion)
		return
	}

	fmt.Printf("发现新版本 v%s，开始下载 %s…\n", res.Release.Version, res.Release.AssetName)
	dlCtx, dlCancel := context.WithTimeout(context.Background(), 180*time.Second)
	defer dlCancel()

	lastPct := -1
	staged, tmpDir, err := updater.DownloadAndStage(dlCtx, res.Release, func(downloaded, total int64) {
		if total > 0 {
			pct := int(downloaded * 100 / total)
			if pct >= lastPct+10 || pct == 100 {
				lastPct = pct
				fmt.Printf("下载进度: %d%% (%d/%d bytes)\n", pct, downloaded, total)
			}
		} else if downloaded > 0 && lastPct < 0 {
			lastPct = 0
			fmt.Printf("正在下载 (%d bytes)…\n", downloaded)
		}
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "下载或校验更新失败: %v\n", err)
		os.Exit(1)
	}

	target := updater.TargetAppBundlePath()
	fmt.Printf("正在安装更新到 %s 并重启…\n", target)
	if err := updater.LaunchReplaceAndRestart(staged, target, tmpDir, os.Getpid()); err != nil {
		_ = os.RemoveAll(tmpDir)
		fmt.Fprintf(os.Stderr, "启动安装程序失败: %v\n", err)
		os.Exit(1)
	}
}

