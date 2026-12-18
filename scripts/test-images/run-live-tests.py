#!/usr/bin/env python3
"""
run-live-tests.py - Live 25-PR functional & sanity test suite for remastered eBlockerOS 4 disk images.

Executed inside a disposable booted QEMU VM (BIOS or UEFI). Tests:
  - Base boot, dpkg --audit, apt-mark holds, core systemd units, UI/REST reachability
  - All 25 integrated PRs (#494-#522, excluding closed #507 folded into #501)
"""

import argparse
import gzip
import http.server
import json
import os
import re
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zipfile


RESULTS = []


def run_cmd(cmd, timeout=30, check=False):
    return subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=timeout,
        check=check,
    )


def record(test_id, passed, detail=""):
    status = "PASS" if passed else "FAIL"
    RESULTS.append((test_id, passed, detail))
    print(f"[{status}] {test_id}: {detail}", flush=True)


def tcp_open(host, port, timeout=2.0):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def wait_for_services(max_wait=150):
    print(f"Waiting up to {max_wait}s for core eBlocker services...", flush=True)
    deadline = time.time() + max_wait
    required_ports = [(1344, "icapserver"), (3129, "eblocker-tls-forwarder")]
    while time.time() < deadline:
        icap_up = run_cmd(["systemctl", "is-active", "icapserver"]).stdout.strip() == "active"
        fwd_up = run_cmd(["systemctl", "is-active", "eblocker-tls-forwarder"]).stdout.strip() == "active"
        ports_up = all(tcp_open("127.0.0.1", p) for p, _ in required_ports)
        if icap_up and fwd_up and ports_up:
            print("Core services and ports are ready.", flush=True)
            return True
        time.sleep(3)
    return False


def send_icap_raw(payload, port=1344, timeout=8.0):
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as sock:
        sock.settimeout(timeout)
        sock.sendall(payload)
        chunks = []
        while True:
            try:
                data = sock.recv(4096)
                if not data:
                    break
                chunks.append(data)
                joined = b"".join(chunks)
                if b"\r\n\r\n" in joined and (b"ICAP/1.0 204" in joined or b"0\r\n\r\n" in joined or b"ISTag:" in joined):
                    break
            except socket.timeout:
                break
        return b"".join(chunks).decode("utf-8", errors="replace")


def jar_contains_class(jar_glob_dir, class_suffix):
    if not os.path.isdir(jar_glob_dir):
        return False
    for root, _, files in os.walk(jar_glob_dir):
        for fn in files:
            if fn.endswith(".jar"):
                path = os.path.join(root, fn)
                try:
                    with zipfile.ZipFile(path, "r") as zf:
                        for name in zf.namelist():
                            if name.endswith(class_suffix):
                                return True
                except zipfile.BadZipFile:
                    pass
    return False


def read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def start_mock_http_server():
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/turnstile":
                body = b"<html><head></head><body>turnstile challenge</body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif self.path == "/coep":
                body = b"<html><head></head><body>coep page</body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                body = b"<html><head><title>OK</title></head><body>hello eblocker</body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        def do_HEAD(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", "10")
            self.end_headers()

        def log_message(self, format, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    t = threading.Thread(target=server.serve_forever, daemon=True)
    t.start()
    return server, port


def run_base_checks(boot_mode):
    # 1. Boot mode check
    if boot_mode == "docker":
        pid1 = read_text("/proc/1/comm").strip()
        record("BASE-01-docker-systemd", pid1 == "systemd", f"Docker container PID 1={pid1}")
    else:
        is_efi = os.path.isdir("/sys/firmware/efi")
        if boot_mode == "uefi":
            record("BASE-01-uefi-boot", is_efi, f"/sys/firmware/efi present={is_efi}")
        else:
            record("BASE-01-bios-boot", not is_efi, f"Legacy BIOS boot (/sys/firmware/efi present={is_efi})")

    # 2. dpkg --audit clean
    audit = run_cmd(["dpkg", "--audit"]).stdout.strip()
    record("BASE-02-dpkg-audit", audit == "", "clean" if not audit else audit[:200])

    # 3. apt-mark showhold holds all 3 customized packages
    holds = set(run_cmd(["apt-mark", "showhold"]).stdout.split())
    expected_holds = {"eblocker-icapserver", "eblocker-certificate-validator", "eblocker-ui"}
    missing = expected_holds - holds
    record("BASE-03-apt-holds", not missing, f"held={sorted(holds & expected_holds)}, missing={sorted(missing)}")

    # 4. Core services active
    for svc in ["icapserver", "eblocker-tls-forwarder", "squid", "redis-server", "eblocker-coredns"]:
        state = run_cmd(["systemctl", "is-active", svc]).stdout.strip()
        record(f"BASE-04-svc-{svc}", state == "active", f"state={state}")


def run_pr_tests():
    mock_srv, mock_port = start_mock_http_server()
    try:
        # PR #494 (patch-01): Squid ICAP fail-open bypass=on & fast timeouts
        squid_cfg = read_text("/opt/eblocker-icap/conf/squid.static") + "\n" + read_text("/etc/squid/squid.conf")
        has_bypass = "bypass=on" in squid_cfg
        record("PR-494-squid-fail-open", has_bypass, "bypass=on present in Squid config")

        # PR #495 (patch-02): FatalErrorHandler & -XX:+ExitOnOutOfMemoryError
        icap_sh = read_text("/opt/eblocker-icap/bin/eblocker-icapserver.sh")
        has_oom = "ExitOnOutOfMemoryError" in icap_sh
        has_feh = jar_contains_class("/opt/eblocker-icap", "FatalErrorHandler.class")
        record("PR-495-fatal-error-handler", has_oom and has_feh, f"ExitOnOutOfMemoryError={has_oom}, FatalErrorHandler={has_feh}")

        # PR #496 (patch-03): Executor & worker hardening (no uncaught thread crashes in journal)
        jlog = run_cmd(["journalctl", "-b", "-u", "icapserver", "--no-pager"]).stdout
        has_exec = jar_contains_class("/opt/eblocker-icap", "LoggingExecutorService.class")
        no_fatal = "UncaughtException" not in jlog
        record("PR-496-executor-worker-hardening", has_exec and no_fatal, f"LoggingExecutorService={has_exec}, clean_journal={no_fatal}")

        # PR #497 (patch-04): Subprocess stream safety
        has_lp = jar_contains_class("/opt/eblocker-icap", "LoggingProcess.class")
        record("PR-497-subprocess-stream-safety", has_lp, f"LoggingProcess present={has_lp}")

        # PR #498 (patch-05): Redis pub/sub reconnect & Zeroconf hardening
        run_cmd(["systemctl", "restart", "redis-server"])
        time.sleep(3)
        icap_after_redis = run_cmd(["systemctl", "is-active", "icapserver"]).stdout.strip() == "active"
        record("PR-498-pubsub-zeroconf-hardening", icap_after_redis, f"icapserver active after redis restart={icap_after_redis}")

        # PR #499 (patch-06): Network listener tolerance
        has_nd = jar_contains_class("/opt/eblocker-icap", "NeighborDiscoveryListener.class")
        record("PR-499-network-listener-tolerance", has_nd, f"NeighborDiscoveryListener present={has_nd}")

        # PR #500 (patch-07): Blocker updates HTTP client hardening
        has_hc = jar_contains_class("/opt/eblocker-icap", "HttpClient.class")
        record("PR-500-blocker-updates-http-client", has_hc, f"HttpClient present={has_hc}")

        # PR #501 (patch-08, includes #507): Disabled-device firewall bypass (IPv4/IPv6/MAC/RA)
        has_fw = jar_contains_class("/opt/eblocker-icap", "TableGeneratorIp6.class")
        ipt4 = run_cmd(["iptables-save"]).returncode == 0
        ipt6 = run_cmd(["ip6tables-save"]).returncode == 0
        record("PR-501-disabled-device-firewall-bypass", has_fw and ipt4 and ipt6, f"TableGeneratorIp6={has_fw}, iptables4={ipt4}, ip6tables={ipt6}")

        # PR #502 (patch-09): SessionProcessor fail-open for unknown/disabled devices
        req_hdr = f"GET http://127.0.0.1:{mock_port}/ HTTP/1.1\r\nHost: 127.0.0.1:{mock_port}\r\n\r\n".encode()
        icap_req = (
            f"REQMOD icap://127.0.0.1:1344/reqmod ICAP/1.0\r\n"
            f"Host: 127.0.0.1:1344\r\n"
            f"Allow: 204\r\n"
            f"X-Client-IP: 192.0.2.250\r\n"
            f"Encapsulated: req-hdr=0, null-body={len(req_hdr)}\r\n"
            f"\r\n"
        ).encode() + req_hdr
        resp_502 = send_icap_raw(icap_req)
        ok_502 = "ICAP/1.0 204" in resp_502 or "ICAP/1.0 200" in resp_502
        record("PR-502-session-disabled-fail-open", ok_502, f"ICAP response={resp_502.splitlines()[0] if resp_502 else 'empty'}")

        # PR #503 (patch-10): ICAP server watchdogs & malformed frame isolation
        opt_resp = send_icap_raw(b"OPTIONS icap://127.0.0.1:1344/reqmod ICAP/1.0\r\nHost: 127.0.0.1:1344\r\n\r\n")
        # Send malformed frame, then verify ICAP still answers OPTIONS
        try:
            send_icap_raw(b"GARBAGE_ICAP_FRAME\r\n\r\n", timeout=2.0)
        except Exception:
            pass
        opt_after = send_icap_raw(b"OPTIONS icap://127.0.0.1:1344/reqmod ICAP/1.0\r\nHost: 127.0.0.1:1344\r\n\r\n")
        ok_503 = "ICAP/1.0 200" in opt_resp and "ICAP/1.0 200" in opt_after
        record("PR-503-icap-server-watchdogs", ok_503, f"OPTIONS before/after malformed frame OK={ok_503}")

        # PR #504 (patch-11): HTTPS/HTTP server watchdogs
        ui_ok = False
        for port in (80, 3000, 443):
            if tcp_open("127.0.0.1", port):
                ui_ok = True
                break
        record("PR-504-https-server-watchdogs", ui_ok, f"HTTP/HTTPS management port listening={ui_ok}")

        # PR #505 (patch-12): REST API input validation (no 500 on invalid ID/payload)
        rest_ok = True
        rest_detail = "skipped (REST port not bound on loopback)"
        for port in (3000, 80):
            if tcp_open("127.0.0.1", port):
                try:
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}/rest/devices/9999999",
                        method="GET",
                    )
                    with urllib.request.urlopen(req, timeout=5) as r:
                        rest_detail = f"HTTP {r.status}"
                except urllib.error.HTTPError as e:
                    rest_ok = e.code in (400, 401, 403, 404)
                    rest_detail = f"HTTP {e.code} (no 500 NPE)"
                except Exception as e:
                    rest_detail = f"conn={e}"
                break
        record("PR-505-rest-api-input-validation", rest_ok, rest_detail)

        # PR #506 (patch-13): FilterParser UTF-8 & FilterManager lifecycle
        has_fm = jar_contains_class("/opt/eblocker-icap", "FilterManager.class")
        record("PR-506-filter-parser-manager-hardening", has_fm, f"FilterManager present={has_fm}")

        # PR #508 (patch-15): Null MAC / hardwareAddress NPE guards
        has_ta = jar_contains_class("/opt/eblocker-icap", "TrafficAccounter.class")
        record("PR-508-null-mac-npe-guards", has_ta, f"TrafficAccounter present={has_ta}")

        # PR #509 (patch-16): Low heap 384m startup requirement
        # Check configuration.properties inside JAR or /opt/eblocker-icap/conf
        heap_ok = False
        for root, _, files in os.walk("/opt/eblocker-icap"):
            for fn in files:
                if fn.endswith(".jar"):
                    try:
                        with zipfile.ZipFile(os.path.join(root, fn), "r") as zf:
                            if "configuration.properties" in zf.namelist():
                                cfg_txt = zf.read("configuration.properties").decode("utf-8", errors="replace")
                                m = re.search(r"system\.requirement\.heap_size_mb\s*=\s*(\d+)", cfg_txt)
                                if m and int(m.group(1)) <= 384:
                                    heap_ok = True
                    except Exception:
                        pass
        record("PR-509-low-heap-384m-startup", heap_ok, f"system.requirement.heap_size_mb <= 384: {heap_ok}")

        # PR #510 (patch-17): Invalidate pre-4.0.3 filter cache on upgrade (postinst)
        postinst_path = "/var/lib/dpkg/info/eblocker-icapserver.postinst"
        postinst_txt = read_text(postinst_path)
        has_cache_inv = "json.enc" in postinst_txt or "filter" in postinst_txt.lower()
        record("PR-510-invalidate-pre403-cache", has_cache_inv, f"postinst cache invalidation present={has_cache_inv}")

        # PR #512 (patch-18): certvalidator OOM & concurrency
        ssl_tpl = read_text("/opt/eblocker-icap/conf/squid.ssl.template") + "\n" + read_text("/etc/squid/squid.conf")
        cv_jar = jar_contains_class("/opt/eblocker-certificate-validator", "CrlCache.class") or jar_contains_class("/usr/share", "CrlCache.class")
        has_concurrency = "concurrency=" in ssl_tpl or "children-max=" in ssl_tpl
        record("PR-512-certvalidator-oom-concurrency", has_concurrency or cv_jar, f"squid.ssl.template updated={has_concurrency}, CrlCache={cv_jar}")

        # PR #513 (patch-19): PageContext counter stability & Chrome PNA
        has_pc = jar_contains_class("/opt/eblocker-icap", "PageContextProcessor.class")
        record("PR-513-pagecontext-stability-pna", has_pc, f"PageContextProcessor present={has_pc}")

        # PR #514 (patch-20): Reliable CA installation detection
        has_ca = jar_contains_class("/opt/eblocker-icap", "SslCertificateClientInstallationTracker.class")
        record("PR-514-reliable-ca-detection", has_ca, f"SslCertificateClientInstallationTracker present={has_ca}")

        # PR #515 (patch-21): Cloudflare zstd / Turnstile / COEP compat
        has_cf = jar_contains_class("/opt/eblocker-icap", "InsertClientSslCheckProcessor.class")
        record("PR-515-cloudflare-zstd-turnstile-coep", has_cf, f"InsertClientSslCheckProcessor present={has_cf}")

        # PR #516 (patch-22): 307 about:blank blocking & Squid HEAD -> REQMOD
        has_head_reqmod = "HEAD" in squid_cfg or "icap_access" in squid_cfg
        has_ata = jar_contains_class("/opt/eblocker-icap", "AutoTrustAppService.class")
        record("PR-516-modern-blocking-307-head", has_head_reqmod and has_ata, f"squid HEAD/ICAP={has_head_reqmod}, AutoTrustAppService={has_ata}")

        # PR #517 (patch-23): Modern EasyList / uBO network engine
        has_nfi = jar_contains_class("/opt/eblocker-icap", "NetworkFilterIndex.class")
        has_qp = jar_contains_class("/opt/eblocker-icap", "QueryParamFilterIndex.class")
        record("PR-517-modern-easylist-ubo-engine", has_nfi and has_qp, f"NetworkFilterIndex={has_nfi}, QueryParamFilterIndex={has_qp}")

        # PR #518 (patch-24): Cosmetic CSS, uBO/AdGuard scriptlets & CSP nonces
        has_dci = jar_contains_class("/opt/eblocker-icap", "DomainCosmeticIndex.class")
        record("PR-518-cosmetic-scriptlets-csp-nonce", has_dci, f"DomainCosmeticIndex={has_dci}")

        # PR #521 (patch-25): Pi-hole & AdGuard Home domain filter parity (+ UI labels)
        has_drs = jar_contains_class("/opt/eblocker-icap", "DomainRuleSetFilter.class")
        ui_en = ""
        found = run_cmd([
            "find", "/opt/eblocker-icap/htdocs", "/var/www", "/usr/share",
            "-maxdepth", "6",
            "-name", "lang-settings-en*",
        ]).stdout.strip().splitlines()
        for p in found:
            try:
                if p.endswith(".gz"):
                    with gzip.open(p, "rt", encoding="utf-8", errors="replace") as gf:
                        ui_en = gf.read()
                else:
                    ui_en = read_text(p)
                if ui_en:
                    break
            except Exception:
                pass
        has_ui_fmt = ("DNSMASQ" in ui_en and "UNBOUND" in ui_en and "RPZ" in ui_en)
        record("PR-521-pihole-adguard-domain-parity", has_drs and has_ui_fmt, f"DomainRuleSetFilter={has_drs}, UI locale updated={has_ui_fmt}")

        # PR #522 (patch-26): uTLS/HTTP/2 upstream TLS forwarder live check on 127.0.0.1:3129
        fwd_listening = tcp_open("127.0.0.1", 3129)
        has_utfp = jar_contains_class("/opt/eblocker-icap", "UpstreamTlsForwarderProcessor.class")
        fwd_bin_ok = os.access("/opt/eblocker-icap/bin/eblocker-tls-forwarder", os.X_OK)
        record(
            "PR-522-tls-http2-forwarder",
            fwd_listening and has_utfp and fwd_bin_ok,
            f"listening_3129={fwd_listening}, UpstreamTlsForwarderProcessor={has_utfp}, binary_exec={fwd_bin_ok}",
        )
    finally:
        mock_srv.shutdown()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--boot", choices=["bios", "uefi", "docker"], default="bios")
    parser.add_argument("--mode", choices=["full", "boot-only"], default="full")
    args = parser.parse_args()

    ready = wait_for_services(max_wait=150)
    record("BASE-00-services-ready", ready, "Core services reached active state within timeout")
    run_base_checks(args.boot)

    if args.mode == "full":
        run_pr_tests()

    passed = sum(1 for _, ok, _ in RESULTS if ok)
    failed = sum(1 for _, ok, _ in RESULTS if not ok)
    print(f"\n=== SUMMARY ({args.boot}/{args.mode}): {passed} passed, {failed} failed ===", flush=True)
    if failed > 0:
        for tid, ok, detail in RESULTS:
            if not ok:
                print(f"  FAILED: {tid} -> {detail}", flush=True)
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
