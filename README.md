# eBlockerOS 4.0.3 Enhanced (Unofficial Community Build)

> **Unofficial Fork & Integrated Release Builder** for [eBlocker Open Source (`eblocker/eblocker`)](https://github.com/eblocker/eblocker).  
> This branch (`release/integrated`) combines **25 open hardening, compatibility, and modern ad-blocking pull requests (`#494–#522`, with `#507` folded into `#501`)** on top of the official **eBlockerOS 4.0.3** base (`eblocker-baseconfig 4.0.3`, `eblocker-squid 7.2-2`) and the latest Debian 12 (Bookworm) security updates, and builds verified disk images automatically via GitHub Actions.

**[Download Ready-to-Flash Images from GitHub Releases →](https://github.com/jimmysofat6864/eblocker-jsf-test/releases)**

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
| `*.deb` & `eblocker-tls-forwarder-linux-*` | Existing eBlockerOS 4 installations | Standalone packages (`eblocker-icapserver`, `eblocker-certificate-validator`, `eblocker-ui`) and Go forwarder binaries. |

> **Package Pinning (`apt-mark hold`):** In all prebuilt images, the three customized packages (`eblocker-icapserver`, `eblocker-certificate-validator`, and `eblocker-ui`) are pinned via `apt-mark hold` so upstream `apt.eblocker.org` updates do not overwrite the integrated patches, while `eblocker-lists`, `eblocker-baseconfig`, `eblocker-coredns`, `eblocker-squid`, and Debian Bookworm packages remain updatable.

---

## What's Included (PRs `#494–#522`)

- **Modern HTTPS & Cloudflare Compatibility (`#515`, `#522`):**
  - `eblocker-tls-forwarder` (Go uTLS + HTTP/2 upstream forwarder on `127.0.0.1:3129`) + `UpstreamTlsForwarderProcessor` so modern HTTPS/HTTP2 sites load cleanly without adding them to Trusted Apps.
  - Strips `zstd` from `Accept-Encoding` on HTML responses and avoids breaking Cloudflare Turnstile challenges, iframes, and `Cross-Origin-Embedder-Policy: require-corp` (`COEP`) pages.
- **Next-Gen Ad & Tracker Blocking (`#516`, `#517`, `#518`, `#521`):**
  - Modern EasyList / uBlock Origin network engine (`!#include` expansion, `$removeparam`, `307` → `about:blank` subresource blocking, Squid `HEAD` → `REQMOD` routing).
  - Cosmetic CSS hiding, uBO/AdGuard scriptlets, `<head>` injection, CSP nonce awareness, and popup/script stripping.
  - Pi-hole & AdGuard Home domain filter syntax parity (`AUTO`, EasyList/Adblock, `dnsmasq`, `Unbound`, `RPZ`, `Regex`) across backend and UI.
- **Stability, Watchdogs & Low-Memory Support (`#494–#514`):**
  - Squid ICAP fail-open (`bypass=on`) and fast timeouts; ICAP & HTTPS/HTTP server watchdogs; fatal OOM escalation (`-XX:+ExitOnOutOfMemoryError`).
  - Low-heap startup (`-Xmx384m` via `system.requirement.heap_size_mb`); `certvalidator` OOM/concurrency fixes; pre-4.0.3 filter cache invalidation on upgrade.
  - Disabled-device isolation across IPv4/IPv6/MAC/RA/RS firewall rules and fail-open `SessionProcessor`; null-MAC NPE guards; REST API input validation; ControlBar counter stability + Chrome Private Network Access (PNA); reliable decrypted-traffic CA installation detection.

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
- [`scripts/test-images/test-x86-qemu.sh`](scripts/test-images/test-x86-qemu.sh) & [`scripts/test-images/run-live-tests.py`](scripts/test-images/run-live-tests.py) — Boots **disposable copies** of the x86 BIOS, UEFI Standard, and 8GB UEFI images in QEMU and runs 34 live checks covering boot mode, services, holds, and all 25 integrated PRs.
- [`scripts/test-images/test-arm64-chroot.sh`](scripts/test-images/test-arm64-chroot.sh) — Verifies the RPi 4/5 `arm64` boot partition, `aarch64` Go binary execution, systemd enablement, `dpkg --audit`, holds, and installed classes.
- [`.github/workflows/build-release-images.yml`](.github/workflows/build-release-images.yml) — Orchestrates the full build, QEMU/`arm64` verification, and GitHub Release publication on `v*` tags or manual `workflow_dispatch`.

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



