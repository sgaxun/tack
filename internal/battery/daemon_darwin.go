//go:build darwin

package battery

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

const (
	DaemonLabel     = "dev.sgaxun.tack.smc"
	DaemonPlistPath = "/Library/LaunchDaemons/dev.sgaxun.tack.smc.plist"
	SocketPath      = "/var/run/tack-smc.sock"
)

type daemonRequest struct {
	Op      string `json:"op"`
	Mode    string `json:"mode,omitempty"`
	Limit   int    `json:"limit,omitempty"`
	Delta   int    `json:"delta,omitempty"`
	Inhibit bool   `json:"inhibit,omitempty"`
}

// DaemonStatus reports the running SMC daemon's detected backend keys.
type DaemonStatus struct {
	OK               bool         `json:"ok"`
	Error            string       `json:"error,omitempty"`
	LimitBackend     string       `json:"limitBackend,omitempty"`
	DischargeBackend string       `json:"dischargeBackend,omitempty"`
	Keys             []SMCKeyMeta `json:"keys,omitempty"`
}

// RunSMCDaemon runs the root LaunchDaemon Unix socket server that applies
// AppleSMC charge-limit and force-discharge writes.
func RunSMCDaemon() error {
	caps := ProbeCapabilities()
	_ = os.Remove(SocketPath)

	ln, err := net.Listen("unix", SocketPath)
	if err != nil {
		return fmt.Errorf("listen %s: %w", SocketPath, err)
	}
	if err := os.Chmod(SocketPath, 0666); err != nil {
		_ = ln.Close()
		return fmt.Errorf("chmod %s: %w", SocketPath, err)
	}

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigCh
		_ = ApplyChargeControl(caps, ModeNormal, 100, 0, false)
		_ = ln.Close()
		_ = os.Remove(SocketPath)
		os.Exit(0)
	}()

	for {
		conn, err := ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			continue
		}
		go handleDaemonConn(conn, caps)
	}
}

func handleDaemonConn(conn net.Conn, caps SMCCapabilities) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))

	sc := bufio.NewScanner(conn)
	if !sc.Scan() {
		return
	}
	var req daemonRequest
	if err := json.Unmarshal(sc.Bytes(), &req); err != nil {
		writeDaemonResp(conn, DaemonStatus{OK: false, Error: err.Error()})
		return
	}

	resp := DaemonStatus{
		OK:               true,
		LimitBackend:     caps.LimitBackend,
		DischargeBackend: caps.DischargeBackend,
	}

	switch req.Op {
	case "ping":
	case "probe":
		resp.Keys = InspectSMCKeys([]string{"CHLS", "CH0J", "CHLT", "CHIE", "CHNC", "CHTE", "CH0B", "CH0C", "BCLM"})
	case "apply":
		if err := ApplyChargeControl(caps, req.Mode, req.Limit, req.Delta, req.Inhibit); err != nil {
			resp.OK = false
			resp.Error = err.Error()
		}
	case "reset":
		if err := ApplyChargeControl(caps, ModeNormal, 100, 0, false); err != nil {
			resp.OK = false
			resp.Error = err.Error()
		}
	default:
		resp.OK = false
		resp.Error = "unknown op"
	}
	writeDaemonResp(conn, resp)
}

func writeDaemonResp(conn net.Conn, resp DaemonStatus) {
	b, _ := json.Marshal(resp)
	_, _ = conn.Write(append(b, '\n'))
}

func callDaemon(req daemonRequest) (DaemonStatus, error) {
	conn, err := net.DialTimeout("unix", SocketPath, 1500*time.Millisecond)
	if err != nil {
		return DaemonStatus{}, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))

	b, err := json.Marshal(req)
	if err != nil {
		return DaemonStatus{}, err
	}
	if _, err := conn.Write(append(b, '\n')); err != nil {
		return DaemonStatus{}, err
	}
	sc := bufio.NewScanner(conn)
	if !sc.Scan() {
		if err := sc.Err(); err != nil {
			return DaemonStatus{}, err
		}
		return DaemonStatus{}, errors.New("empty daemon response")
	}
	var resp DaemonStatus
	if err := json.Unmarshal(sc.Bytes(), &resp); err != nil {
		return DaemonStatus{}, err
	}
	if !resp.OK {
		return resp, errors.New(resp.Error)
	}
	return resp, nil
}

// DaemonAvailable returns true if the privileged SMC daemon socket responds to ping.
func DaemonAvailable() bool {
	st, err := PingDaemon()
	return err == nil && st.OK
}

// PingDaemon queries the SMC daemon status.
func PingDaemon() (DaemonStatus, error) {
	return callDaemon(daemonRequest{Op: "ping"})
}

// ProbeDaemonKeys inspects SMC keys from the root daemon.
func ProbeDaemonKeys() ([]SMCKeyMeta, error) {
	st, err := callDaemon(daemonRequest{Op: "probe"})
	return st.Keys, err
}

// ApplyViaDaemon applies the desired SMC charging control mode via the root daemon.
func ApplyViaDaemon(mode string, limit, delta int, inhibit bool) error {
	_, err := callDaemon(daemonRequest{
		Op:      "apply",
		Mode:    mode,
		Limit:   limit,
		Delta:   delta,
		Inhibit: inhibit,
	})
	return err
}

// ResetViaDaemon restores normal 100% charging and disables force discharge.
func ResetViaDaemon() error {
	_, err := callDaemon(daemonRequest{Op: "reset"})
	return err
}

// InstallDaemon prompts once for administrator privileges and installs Tack's
// LaunchDaemon plist so SMC writes work across sleeps and reboots.
func InstallDaemon(execPath string) error {
	if strings.TrimSpace(execPath) == "" {
		return errors.New("empty executable path")
	}
	plist := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>%s</string>
	<key>ProgramArguments</key>
	<array>
		<string>%s</string>
		<string>--smc-daemon</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
</dict>
</plist>
`, DaemonLabel, xmlEscape(execPath))

	tmpFile, err := os.CreateTemp("", "tack-smc-*.plist")
	if err != nil {
		return err
	}
	tmpPath := tmpFile.Name()
	defer os.Remove(tmpPath)
	if _, err := tmpFile.WriteString(plist); err != nil {
		_ = tmpFile.Close()
		return err
	}
	_ = tmpFile.Close()

	shCmd := fmt.Sprintf(
		"launchctl bootout system/%s 2>/dev/null || true; cp %s %s && chmod 644 %s && chown root:wheel %s && launchctl bootstrap system %s",
		DaemonLabel,
		shellQuote(tmpPath),
		shellQuote(DaemonPlistPath),
		shellQuote(DaemonPlistPath),
		shellQuote(DaemonPlistPath),
		shellQuote(DaemonPlistPath),
	)
	return runAdminShell(shCmd)
}

// UninstallDaemon prompts for administrator privileges and removes the LaunchDaemon.
func UninstallDaemon() error {
	_ = ResetViaDaemon()
	shCmd := fmt.Sprintf(
		"launchctl bootout system/%s 2>/dev/null || true; rm -f %s %s",
		DaemonLabel,
		shellQuote(DaemonPlistPath),
		shellQuote(SocketPath),
	)
	return runAdminShell(shCmd)
}

func runAdminShell(shCmd string) error {
	escaped := strings.ReplaceAll(shCmd, `\`, `\\`)
	escaped = strings.ReplaceAll(escaped, `"`, `\"`)
	script := fmt.Sprintf(`do shell script "%s" with administrator privileges`, escaped)
	cmd := exec.Command("/usr/bin/osascript", "-e", script)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "'\"'\"'") + "'"
}

func xmlEscape(s string) string {
	r := strings.NewReplacer(
		"&", "&amp;",
		"<", "&lt;",
		">", "&gt;",
		`"`, "&quot;",
		"'", "&apos;",
	)
	return r.Replace(s)
}
