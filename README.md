# eBlockerOS 4.0.3 Enhanced (Unofficial Community Build)

> **Unofficial Fork & Integrated Release Builder** for [eBlocker Open Source (`eblocker/eblocker`)](https://github.com/eblocker/eblocker).  
> This branch (`release/integrated`) combines **25 open hardening, compatibility, and modern ad-blocking pull requests (`#494–#522`, with `#507` folded into `#501`)** on top of the official **eBlockerOS 4.0.3** base (`eblocker-baseconfig 4.0.3`, `eblocker-squid 7.2-2`) and the latest Debian 12 (Bookworm) security updates, and builds verified disk images automatically via GitHub Actions.

**[Download Ready-to-Flash Images from GitHub Releases →](https://github.com/jimmysofat6864/eBlocker-Enhanced/releases)**

---

## Which Image Should I Download?

All images are clean, never-booted factory builds (SSH/root remain locked until configured, with no preloaded test state or remembered devices):

| Image Asset | Target Hardware / Hypervisor | Notes |
|---|---|---|
| `eBlockerOS-*-amd64-bios.img.xz` | x86_64 PCs / Thin Clients (Legacy MBR/BIOS) | Flash with BalenaEtcher or Raspberry Pi Imager. |
| `eBlockerOS-*-amd64-uefi.img.xz` | x86_64 Mini-PCs, Thin Clients, NUCs, Proxmox OVMF (UEFI, 16GB+ drives) | GPT + FAT32 EFI partition (`BOOTX64.EFI`). **Disable Secure Boot** in BIOS/UEFI. |
| `eBlockerOS-*-amd64-uefi-8gb.img.xz` | Strict 8GB internal SSDs / mSATA (e.g. Dell Wyse 5070, Chromeboxes) | Safely shrunk to `7,200 MiB` (`< 7.45 GiB`) with UEFI GPT layout. **Disable Secure Boot**. |
| `eBlockerOS-*-amd64-bios.ova` | VirtualBox / Proxmox / VMware | Pre-packaged OVA appliance (`streamOptimized` VMDK + OVF + SHA-256 manifest). |
| `eBlockerOS-*-rpi4-rpi5-arm64.img.xz` | Raspberry Pi 4 & Raspberry Pi 5 (64-bit `arm64`) | Includes native `linux/arm64` `eblocker-tls-forwarder` binary. |
| [`ghcr.io/jimmysofat6864/eblocker-enhanced:latest`](https://github.com/jimmysofat6864/eBlocker-Enhanced/pkgs/container/eblocker-enhanced) | Docker (`linux/amd64` & `linux/arm64`) | Multi-arch full eBlockerOS 4 (`systemd`) container built from our patched rootfs. Uses `macvlan` + persistent `/eblocker-root` volume. |
| `*.deb` & `eblocker-tls-forwarder-linux-*` | Existing eBlockerOS 4 installations | Standalone packages (`eblocker-icapserver`, `eblocker-certificate-validator`, `eblocker-ui`) and Go forwarder binaries. |

> **Package Pinning (`apt-mark hold`):** In all prebuilt images and Docker containers, the three customized packages (`eblocker-icapserver`, `eblocker-certificate-validator`, and `eblocker-ui`) are pinned via `apt-mark hold` so upstream `apt.eblocker.org` updates do not overwrite the integrated patches, while `eblocker-lists`, `eblocker-baseconfig`, `eblocker-coredns`, `eblocker-squid`, and Debian Bookworm packages remain updatable.

### Running with Docker (`linux/amd64` & `linux/arm64`)

The multi-arch Docker image is published on **[GitHub Packages (`ghcr.io/jimmysofat6864/eblocker-enhanced`)](https://github.com/jimmysofat6864/eBlocker-Enhanced/pkgs/container/eblocker-enhanced)** and automatically pulls the right build for Intel/AMD (`amd64`) or Raspberry Pi / ARM servers (`arm64`):

```bash
docker pull ghcr.io/jimmysofat6864/eblocker-enhanced:latest
```

> **Inspiration & Credit:** The Docker wrapper architecture (`--privileged`, `macvlan` networking, persistent `/eblocker-root` volume, and `systemd` chroot init) is inspired by and drop-in compatible with **[`shedowe/eblocker`](https://hub.docker.com/r/shedowe/eblocker)** (originally shared on the [eBlocker Community Forum](https://eblocker.org/community/main-forum/there-is-now-an-eblocker-4-docker-image-available-for-testing-v-4-0-2/)). Rather than repackaging that image directly, our CI builds both `amd64` and `arm64` Docker images straight from our clean remastered eBlockerOS 4.0.3 root filesystems with all 25 PRs applied.

See [`docker/docker-compose.yml`](docker/docker-compose.yml) for a ready-to-edit Compose file:

```yaml
services:
  eblocker:
    image: ghcr.io/jimmysofat6864/eblocker-enhanced:latest
    container_name: eblocker-ct
    hostname: eblocker
    privileged: true
    mac_address: "02:EB:40:12:34:56"
    networks:
      eblocker-macvlan:
        ipv4_address: 192.168.1.20
    volumes:
      - eblocker-root:/eblocker-root
    restart: unless-stopped

volumes:
  eblocker-root:
    driver: local

networks:
  eblocker-macvlan:
    driver: macvlan
    driver_opts:
      parent: eth0            # Your host's physical NIC (e.g. eth0, enp3s0, ens18)
    ipam:
      config:
        - subnet: 192.168.1.0/24
          gateway: 192.168.1.1
```

> **Notes:** Replace `parent`, `subnet`, `gateway`, and `ipv4_address` with values matching your LAN. Inside the eBlocker UI, leave network mode on **Automatic/DHCP** (Docker `macvlan` keeps the static IP). No root password is hardcoded; use `docker exec -it eblocker-ct chroot /eblocker-root /bin/bash` if you ever need shell access.

---

## What's New & Why It Matters

This build fixes the most common pain points in stock eBlockerOS 4 (broken modern HTTPS sites, Cloudflare loops, outdated filter list formats, memory leaks/freezes, false CA certificate popups, and resetting ControlBar counters) while staying 100% compatible with the eBlockerOS 4 UI and setup wizard.

### Key User-Facing Improvements

- **Works on far more websites — far fewer "Trusted Apps" needed (`#522`, `#515`, `#516`):**
  Many modern websites (especially behind Cloudflare or strict CDNs) block Java/Squid TLS fingerprints or break on HTTP/1.1. A new lightweight `eblocker-tls-forwarder` (using browser-like uTLS + HTTP/2) plus smarter HTTPS/HTML handling lets those sites load normally **with HTTPS ad-blocking still active**—no more whitelisting whole domains as Trusted Apps just to get a page to load.
- **Cloudflare, Turnstile & modern web-app compatibility (`#515`):**
  Stops eBlocker from interfering with Cloudflare Turnstile human-verification widgets, embedded iframes, `zstd`-compressed HTML responses, and `Cross-Origin-Embedder-Policy` (`COEP`) pages.
- **uBlock Origin, AdGuard & Pi-hole filter list parity (`#517`, `#518`, `#521`, `#506`, `#510`):**
  - **Pattern/HTTPS filters:** Upgraded to understand modern EasyList, uBlock Origin, and AdGuard rules—including `!#include` sub-lists, `$removeparam` (stripping tracking parameters from URLs), modern `307` → `about:blank` subresource blocking, cosmetic element hiding (`##`), anti-adblock/popup scriptlets (`##+js(...)`), and CSP `nonce` support.
  - **Domain/DNS filters:** Adds support for **AdGuard Home / EasyList (`||domain^`, `@@||allow^`)**, **Pi-hole / Hosts**, **Dnsmasq**, **Unbound**, **RPZ**, **Regex**, and **Auto-Detect** directly in the eBlocker settings UI.
- **Smarter HTTPS Certificate (CA) detection — fewer annoying popups (`#514`):**
  Instead of guessing whether a device installed the eBlocker HTTPS certificate, eBlocker now verifies actual decrypted HTTPS traffic proof, dramatically reducing false "Install Certificate" nag screens.
- **Fixed ControlBar blocked counters & Chrome compatibility (`#513`):**
  Fixes the bug where the blocked-ads counter in the ControlBar randomly resets or drops to zero mid-browsing, and adds Chrome Private Network Access (`PNA`) headers so the ControlBar works reliably in modern Chromium browsers.
- **Stops memory leaks, freezes & sudden internet outages (`#494–#500`, `#503`, `#504`, `#509`, `#512`):**
  - Eliminates `certvalidator` OOM crashes and Squid helper bottlenecks that caused eBlocker to hang or overheat.
  - Adds **Squid ICAP fail-open (`bypass=on`)** and fast timeouts—even if the ICAP server restarts or gets overloaded, your internet keeps working instead of hanging.
  - Lowers the minimum JVM heap requirement so low-memory setups (`-Xmx384m`) boot reliably, and adds watchdogs/auto-recovery across ICAP, HTTP/HTTPS, Redis, and background workers.
- **True "Disabled Device" bypass on both IPv4 & IPv6 (`#501`, `#502`, `#505`, `#508`):**
  When you disable protection for a device in the dashboard, eBlocker now cleanly bypasses it across IPv4, IPv6, ULA, and Router Advertisements (`RA`/`RS`/`NAT`), fails open in ICAP sessions, and guards against null-MAC crashes and invalid REST API inputs.

---

### Full List of All 25 Integrated Pull Requests (`#494–#522`)

> *Note: PR `#507` was closed upstream because its IPv6 Router Advertisement isolation changes were folded directly into `#501`.*

<details>
<summary><strong>Click to expand all 25 PRs (plain-English impact + technical summary)</strong></summary>

#### Modern HTTPS, Cloudflare & Compatibility
| PR | What It Does for Users | Technical Summary |
|---|---|---|
| [`#522`](https://github.com/eblocker/eblocker/pull/522) | Modern HTTPS websites load cleanly without forcing you to add them to Trusted Apps | Adds Go-based `eblocker-tls-forwarder` (uTLS + HTTP/2 on `127.0.0.1:3129`) + `UpstreamTlsForwarderProcessor` in ICAP REQMOD |
| [`#515`](https://github.com/eblocker/eblocker/pull/515) | Fixes broken Cloudflare Turnstile captchas, embedded iframes, and garbled/blocked pages | Strips `zstd` from `Accept-Encoding` on HTML; skips injection on Turnstile, iframes, and `COEP` (`require-corp`) responses |
| [`#514`](https://github.com/eblocker/eblocker/pull/514) | Stops repeated false "Install eBlocker Certificate" popups on devices that already have it | Updates `SslCertificateClientInstallationTracker` & `InsertClientSslCheckProcessor` to use decrypted HTTPS traffic proof |
| [`#513`](https://github.com/eblocker/eblocker/pull/513) | Keeps ControlBar blocked-ad counts accurate and working in modern Chrome | Fixes `PageContext` / `PageContextStore` counter zeroing and adds Chrome Private Network Access (`PNA`) headers |

#### Modern Ad-Blocking, Cosmetic Rules & Filter Lists
| PR | What It Does for Users | Technical Summary |
|---|---|---|
| [`#521`](https://github.com/eblocker/eblocker/pull/521) | Use Pi-hole, AdGuard Home, Dnsmasq, Unbound, or RPZ blocklists directly in eBlocker | Adds `DomainRuleSetParser`, `DomainRuleSetFilter`, `DomainIncludeExpander`, and new format options in `eblocker-ui` |
| [`#518`](https://github.com/eblocker/eblocker/pull/518) | Blocks modern anti-adblock popups and hides leftover ad containers cleanly | Upgrades cosmetic CSS, uBO/AdGuard scriptlets (`DomainCosmeticIndex`), `<head>` injection, CSP `nonce` handling, and popup stripping |
| [`#517`](https://github.com/eblocker/eblocker/pull/517) | Supports modern uBlock Origin / EasyList filter syntax and strips tracking URL params | Adds `NetworkFilterIndex`, `QueryParamFilterIndex` (`$removeparam`), `EasyListIncludeExpander` (`!#include`), and `EasyListPreprocessor` |
| [`#516`](https://github.com/eblocker/eblocker/pull/516) | Cleaner blocking of ad scripts/pixels and fewer false AutoTrustApp triggers | Uses `307` → `about:blank` subresource blocking, routes Squid `HEAD` requests to `REQMOD`, and hardens `AutoTrustAppService` guards |
| [`#510`](https://github.com/eblocker/eblocker/pull/510) | Ensures new filter parser rules take effect immediately on upgrade | Invalidates stale pre-4.0.3 `FilterStore` `.json.enc` caches in `eblocker-icapserver` `postinst` |
| [`#506`](https://github.com/eblocker/eblocker/pull/506) | Prevents international/UTF-8 filter lists from failing to parse or crashing | Streams filter lists in UTF-8 in `FilterParser` and hardens `FilterManager` lifecycle |

#### Memory Leaks, Low-RAM Support & Crash Resilience
| PR | What It Does for Users | Technical Summary |
|---|---|---|
| [`#512`](https://github.com/eblocker/eblocker/pull/512) | Stops SSL certificate helper OOM crashes and page-load stalls | Bounds `CrlCache` memory in `eblocker-certificate-validator` and tunes Squid SSL helper concurrency in `squid.ssl.template` |
| [`#509`](https://github.com/eblocker/eblocker/pull/509) | Allows eBlocker to boot smoothly on lower-memory hardware | Lowers `system.requirement.heap_size_mb` in `configuration.properties` to support `-Xmx384m` startup |
| [`#504`](https://github.com/eblocker/eblocker/pull/504) | Keeps the eBlocker web UI / HTTPS server responsive under errors | Adds HTTP/HTTPS server watchdogs in `EblockerHttpsServer` and fatal `Error` escalation in `ExceptionLogger` |
| [`#503`](https://github.com/eblocker/eblocker/pull/503) | Prevents a single bad web request from stalling or crashing ad-blocking | Adds ICAP server watchdogs and fail-open per-request/transaction error isolation in `TransactionHandler` & `IcapRequestHandler` |
| [`#500`](https://github.com/eblocker/eblocker/pull/500) | Prevents dead/slow custom filter URLs from hanging eBlocker updates | Adds strict HTTP client timeouts/validation and safer update error handling in `BlockerService` & `HttpClient` |
| [`#499`](https://github.com/eblocker/eblocker/pull/499) | Prevents malformed LAN packets from killing device discovery | Isolates per-packet and per-entry errors across ARP, DHCP, NDP, and OpenVPN discovery listeners |
| [`#498`](https://github.com/eblocker/eblocker/pull/498) | Keeps eBlocker working if Redis restarts or Zeroconf hits an error | Hardens `JedisPubSubService` reconnects and `ZeroconfRegistrationService` startup/callback error handling |
| [`#497`](https://github.com/eblocker/eblocker/pull/497) | Prevents background system scripts from hanging on unread output | Guards `LoggingProcess` stream readers and `ScriptRunnerUnix` against uncaught errors |
| [`#496`](https://github.com/eblocker/eblocker/pull/496) | Stops background worker threads from silently dying | Hardens `LoggingExecutorService`, `RetryingRunnable`, and worker loops against uncaught exceptions |
| [`#495`](https://github.com/eblocker/eblocker/pull/495) | Ensures clean systemd auto-recovery if an unrecoverable OutOfMemoryError occurs | Adds `FatalErrorHandler`, `-XX:+ExitOnOutOfMemoryError` in `eblocker-icapserver.sh`, and startup/shutdown escalation |
| [`#494`](https://github.com/eblocker/eblocker/pull/494) | Keeps your internet working even if ICAP is busy or restarting | Enables Squid ICAP `bypass=on` fail-open and fast ICAP connect/IO timeouts in `squid.static` |

#### Privacy Isolation, Firewall & API Safety
| PR | What It Does for Users | Technical Summary |
|---|---|---|
| [`#501`](https://github.com/eblocker/eblocker/pull/501) | Disabling a device in eBlocker actually stops all filtering/tracking on IPv4 & IPv6 | Enforces disabled-device bypass across MAC, IPv4, IPv6, ULA, and IPv6 RA/RS/NAT allowlists (includes `#507`) |
| [`#502`](https://github.com/eblocker/eblocker/pull/502) | Disabled or unknown devices never get blocked or injected by ICAP | Fails open in `SessionProcessor` and `SessionStore` for disabled or unrecognized devices |
| [`#508`](https://github.com/eblocker/eblocker/pull/508) | Prevents crashes when devices lack a MAC address | Adds null-MAC / `hardwareAddress` guards in `FirewallConfigurationBase`, `IpAddressValidator`, and `TrafficAccounter` |
| [`#505`](https://github.com/eblocker/eblocker/pull/505) | Prevents UI/API errors on missing or stale device/blocker entries | Adds REST API input validation and null/stale entity guards across `Device`, `Blocker`, and `ControlBar` controllers |

</details>

---

## Repository Branches & Build / Test Pipeline

- **`release/integrated` (default branch):** Integration branch containing all 25 PRs, the unified image build/test scripts, and the GitHub Actions release workflow.
- **`develop`:** Clean mirror of upstream `eblocker/eblocker:develop` (preserved untouched for syncing future upstream releases such as eBlockerOS 4.1).
- **`patch-01-*` … `patch-26-*`:** Individual upstream PR branches for PRs `#494–#522`.

### Automated Image Build & 25-PR Verification Scripts

- [`scripts/build-images/build-artifacts.sh`](scripts/build-images/build-artifacts.sh) — Builds the 3 modified `.deb` packages via Maven (JDK 11) and cross-compiles `eblocker-tls-forwarder` for `linux/amd64` and `linux/arm64`.
- [`scripts/build-images/remaster-image.sh`](scripts/build-images/remaster-image.sh) — Downloads & SHA-256 verifies official eBlockerOS 4 base images (`amd64` and RPi `arm64`), upgrades to upstream `4.0.3`, runs an isolated safety-checked Debian Bookworm `dist-upgrade`, installs the patched `.deb`s + Go binary, and holds the 3 customized packages.
- [`scripts/build-images/convert-uefi.sh`](scripts/build-images/convert-uefi.sh) — Converts the patched x86_64 BIOS image into GPT/UEFI Standard and 8GB Shrunken images (adapted from [eBlocker-Legacy-Boot-to-UEFI-Converter](https://github.com/e94904/eBlocker-Legacy-Boot-to-UEFI-Converter)).
- [`scripts/build-images/build-ova.sh`](scripts/build-images/build-ova.sh) — Packages the patched x86_64 image into a VirtualBox/Proxmox `.ova`.
- [`scripts/build-images/build-docker-image.sh`](scripts/build-images/build-docker-image.sh) & [`docker/`](docker/) — Packages the clean remastered `amd64` and `arm64` root filesystems into multi-arch Docker images (`ghcr.io/jimmysofat6864/eblocker-enhanced`).
- [`scripts/test-images/test-x86-qemu.sh`](scripts/test-images/test-x86-qemu.sh) & [`scripts/test-images/run-live-tests.py`](scripts/test-images/run-live-tests.py) — Boots **disposable copies** of the x86 BIOS, UEFI Standard, and 8GB UEFI images in QEMU and runs 34 live checks covering boot mode, services, holds, and all 25 integrated PRs.
- [`scripts/test-images/test-arm64-chroot.sh`](scripts/test-images/test-arm64-chroot.sh) — Verifies the RPi 4/5 `arm64` boot partition, `aarch64` Go binary execution, systemd enablement, `dpkg --audit`, holds, and installed classes.
- [`scripts/test-images/test-docker.sh`](scripts/test-images/test-docker.sh) — Boots **disposable** `amd64` and `arm64` Docker containers with live `systemd` and runs the full 34-check, 25-PR test suite on both architectures.
- [`.github/workflows/build-release-images.yml`](.github/workflows/build-release-images.yml) — Orchestrates the full build, QEMU/`arm64`/Docker verification, multi-arch GHCR push, and GitHub Release publication on `v*` tags or manual `workflow_dispatch`.

## Credits & Acknowledgments

- **[eBlocker Open Source (`eblocker/eblocker`)](https://github.com/eblocker/eblocker):** Upstream eBlockerOS 4 base system, packages, and open-source project.
- **[`shedowe/eblocker`](https://hub.docker.com/r/shedowe/eblocker) ([eBlocker Community Forum](https://eblocker.org/community/main-forum/there-is-now-an-eblocker-4-docker-image-available-for-testing-v-4-0-2/)):** Original community eBlocker 4 Docker image whose `systemd` + `/eblocker-root` + `macvlan` wrapper architecture inspired our multi-arch Docker build.
- **[`e94904/eBlocker-Legacy-Boot-to-UEFI-Converter`](https://github.com/e94904/eBlocker-Legacy-Boot-to-UEFI-Converter):** Basis for our x86_64 BIOS-to-UEFI and 8GB shrunken UEFI image conversion pipeline.

---

# Upstream Developer Guide: eBlocker backend and UI

## Prerequisites

You need Java 11, Maven and Redis.

In the following sections it is assumed that you install everything below a source directory, e.g.

    export SRC=/home/user/src

However, some files must be installed unter `/opt`.

## Dependencies

This project is dependent on these projects:

* eblocker-top
* eblocker-crypto
* eblocker-registration-api
* netty-icap
* restexpress

These can be cloned as follows: https://github.com/eblocker.

    cd $SRC
    git clone https://github.com/eblocker/eblocker-top.git
    git clone https://github.com/eblocker/eblocker-crypto.git
    git clone https://github.com/eblocker/eblocker-registration-api.git
    git clone https://github.com/eblocker/netty-icap.git
    git clone https://github.com/eblocker/RestExpress.git


## Build and test backend and frontend

    cd $SRC
    git clone https://github.com/eblocker/eblocker.git
    cd eblocker
    mvn test

### Known problems
#### eblocker-ui tests fail

If the tests of the eblocker-ui module fail and the log (not at the end) says something like this:

    [launcher]: Starting browser PhantomJS
    [phantomjs.launcher]: Auto configuration failed
    ... Cannot open the shared object file: File or directory not found

Then the following environment variable could be missing in the system:

    OPENSSL_CONF=/etc/ssl/

To solve the problem, the variable can be entered in the /etc/environment file

## Configure backend

Create these directories and make sure you can write to them:

    mkdir /opt/eblocker-icap
    mkdir /opt/eblocker-icap/conf
    mkdir /opt/eblocker-icap/conf/eblocker
    mkdir /opt/eblocker-icap/conf/filter
    mkdir /opt/eblocker-icap/keys
    mkdir /opt/eblocker-icap/network
    mkdir /opt/eblocker-icap/registration
    mkdir /opt/eblocker-icap/tmp
    mkdir /opt/eblocker-network
    mkdir /opt/eblocker-network/bin
    mkdir /opt/eblocker-lists
    mkdir /opt/eblocker-lists/lists

    mkdir /var/cache/eblocker-icap
    mkdir /var/cache/eblocker-icap/domainblacklist
    mkdir /var/cache/eblocker-icap/domainblacklist/lists
    mkdir /var/cache/eblocker-icap/domainblacklist/profiles

Linux: Make sure you can write to them

    chown $USER /opt/eblocker-icap -R
    chown $USER /opt/eblocker-network -R
    chown $USER /opt/eblocker-lists -R

    chown $USER /var/cache/eblocker-icap -R

Create the following configuration file:

    /opt/eblocker-icap/conf/configuration.properties

Content:

    documentRoot=/home/user/src/eblocker/eblocker-ui/build
    redis.snapshot.directory=/home/user/src/redis

    # only if your network interface is not eth0:
    network.interface.name=ethXYZ

    # only necessary on macOS and Linux:
    system.path.cpu.info=/home/user/src/eblocker/eblocker-icapserver/src/test/resources/test-data/cpuinfo.txt

Create the following shell script and make it executable:

    /opt/eblocker-network/bin/script_wrapper

Content:

    #!/bin/sh

    exit 0

Linux: Make it executable

    chmod +x /opt/eblocker-network/bin/script_wrapper

### IPv6

IPV6 must be activated to be able to test the full range of functions locally. Otherwise, exceptions are thrown at startup.

## Start Redis DB

### With docker

    docker run --name redisEblocker -v /home/user/src/redis:/data -d -p 127.0.0.1:6379:6379 redis:latest --save 60 1

Set the key `gateway` to your router's IP address, e.g.

    redis-cli set gateway 192.168.1.1

### Without docker
Create a directory for the redis DB and start the `redis-server` process there:

    mkdir $SRC/redis
    cd $SRC/redis
    redis-server

Set the key `gateway` to your router's IP address, e.g.

    redis-cli set gateway 192.168.1.1

## Start backend

### IDE

Start class `eblocker/eblocker-icapserver/src/main/java/org/eblocker/server/app/EblockerServerApp.java` from your IDE. (A preconfigured runner is available in the project for IntelliJ)

### Maven
You can also start this class with Maven:

    cd $SRC/eblocker/eblocker-icapserver
    mvn exec:exec

Now you should be able to access the settings app at <http://localhost:3000/>.

# Miscellaneous

## Create a new device

Publish a new ARP_IN event:

    redis-cli  PUBLISH arp:in "2/a483e7511cef/172.20.10.8/a483e7511c88/172.20.10.5"

where the first IP is from your local subnet (the second IP does not matter). For even more devices, you need to change the MAC and the first IP.

## Update lists

Fork/clone eblocker-lists

    cd $SRC
    git clone https://github.com/eblocker/eblocker-lists.git

and run

    mvn package -Pupdate-lists -Dmaven.test.skip=true
    
After that, copy the result to your local installation:

    rm -r /opt/eblocker-lists/lists
    cp -r target/package/eblocker-lists/lists /opt/eblocker-lists/
    
## Create SSL errors

You can use the following script to simulate the detection of an SSL error:

    NOW=`date +"%Y/%m/%d %T"`
    if [ -z "$1" ]
      then
        STAMP=`date +%Y-%m-%d-%H-%M-%S`
        DOMAIN="$STAMP-autogen.com"
    else
        DOMAIN=$1
    fi
    /bin/echo "$NOW kid1| eblkr: 20:X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY log_addr: 172.20.10.6:57608 host: 169.50.46.74 sni: $DOMAIN cert: FOO" >> /var/log/squid/cache.log
    
Either pass a domain name as argument or let the script generate a name based on the current timestamp.

## Reset local development environment

To reset the local development environment up to the point where the activation wizard appears:
 
 1. Stop the icapserver and the Redis server
 1. Remove the Redis DB `$src/redis/dump.rdb`
 1. Remove the file `/opt/eblocker-icap/registration/registration.properties`



