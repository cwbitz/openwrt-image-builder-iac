# Configuration

How the inventory is laid out, the per-variant build schema, module/package
selection, network/system/statistics settings, mirrors, and where firmware
secrets live.

## Inventory model

One inventory host = one build **machine**; a machine's **variants** live in its
own `host_vars`.

| Location | Purpose |
|----------|---------|
| `inventory/hosts.yml` | the `builders` group: one host per machine, each with its `ansible_host` |
| `inventory/group_vars/all/main.yml` | committed project-owned baseline: connection-plugin defaults, vault-password mappings and the per-machine vault path |
| `inventory/group_vars/builders/main.yml` | machine-wide operator overrides, local-only (e.g. `users`, `sshd`) |
| `inventory/host_vars/<machine>/main.yml` | that machine's machine-wide knobs (`is_test_host`, `mirrors`, `custom_overlay_root`) and its `build_variants` list |
| `inventory/host_vars/<machine>/vault.yml` | that machine's connection secrets |
| `inventory/knob_schema.yml` | committed validation expression per top-level operator knob |

The committed files are `inventory/hosts.yml.example`, the project-owned baseline
`group_vars/all/main.yml`, and the `group_vars/builders/*.example` +
`host_vars/example/` templates; the real files are gitignored.

## Knob validation

`inventory/knob_schema.yml` declares one validation expression per top-level
operator knob, and `playbooks/validate_knobs.yml` asserts every value against it
plus the structure of each `build_variants` entry (including the nested
`network`, `system`, and `statistics` blocks). `make lint` and `make build` run
it before any change, so a malformed knob fails with its name and the received
value instead of midway through a build. The schema must cover every top-level
key of the union of `inventory/host_vars/example/main.yml` and
`inventory/group_vars/builders/main.yml.example`; the play fails when they drift
apart.

## Variant schema

Each entry in a machine's `build_variants` list describes one build. `name` is
required and must be unique within the machine; every other key is optional and
falls back to the role default.

| Key | Meaning |
|-----|---------|
| `name` | Variant name; forms the build id `<machine>-<variant>` |
| `imagebuilder_image` | **[REQUIRED]** official ImageBuilder image (`openwrt/imagebuilder:<tag>`) |
| `target_profile` | Build profile (empty ⇒ the target's first profile; `make info` lists them) |
| `role` | `router`, `ap` or `generic` (default `generic`); `router` merges `inventory/group_vars/all/router_requirements.yml` |
| `force_pull` | Force a fresh pull of the ImageBuilder image; needed only for a mutable tag such as `x86-64-SNAPSHOT` |
| `packages` | Exact package list passed to ImageBuilder (`-pkg` removes a package) |
| `custom_overlay` | Explicit per-variant overlay directory (absolute path); empty ⇒ `<custom_overlay_root>/<name>` (see [Custom overlay](#custom-overlay)) |
| `network` | LAN first-boot configuration (see [Network](#network)) |
| `system` / `statistics` / `administration` / `ap_uplink` | Module mappings; listing any field enables the module (see [Modules](#modules)) |
| `disable-ipv6` | Boolean flag; `true` disables IPv6, RA, and DHCPv6 on LAN/WAN |
| `extra_firmware_name` | Tag inserted into the output filename after the version; ImageBuilder adds the separators (keep it distinct per variant) |
| `disabled_services` | Space-separated init.d service names to disable in the image |
| `rootfs_partsize` | Root filesystem partition size in MB, 64–32768 (empty ⇒ target default) |
| `mirrors.openwrt` | Use `mirror` for package repos and the setup tarball (release images) |

`imagebuilder_image` tags follow `<target>-<subtarget>[-<version>]` or
`<arch>[-<version>]` (see hub.docker.com/r/openwrt/imagebuilder/tags). The
example carries a placeholder that preflight refuses until it is replaced.
`make build VARIANT=<name>` builds only that entry of each selected machine.

No firmware secrets are baked into the image: set the WAN (PPPoE/DHCP) and the
root password after first boot.

## Modules

A module is enabled by listing any of its fields. Omitting the block, or leaving
an empty mapping such as `system: {}`, keeps the module disabled. Unknown keys
inside a module mapping are rejected by `make lint` / `make build`, so a typo
cannot silently disable a module. `disable-ipv6` is a plain boolean flag. A
module contributes first-boot overlay files; packages are explicit in `packages`
unless the module manages them (`statistics` does).

| Module | Description | Variant keys |
|--------|-------------|--------------|
| `system` | Hostname, timezone, and zonename | `hostname`, `timezone`, `zonename` |
| `disable-ipv6` | Disable IPv6, RA, and DHCPv6 on LAN/WAN | `true` / `false` |
| `statistics` | collectd + LuCI statistics configuration | `interfaces`, `sensors`, `irq`, `rrd_timespans` |
| `administration` | Initial root password, SSH listen interface/port, `authorized_keys` permissions | `root_password`, `ssh.interface`, `ssh.port` |
| `ap_uplink` | Fold an AP trunk port into the LAN bridge on first boot | `trunk_port` |

`network` is **not** a module: when a variant's `network` block is non-empty,
the role renders it with the same presence-based rule.

### AP uplink

`ap_uplink` is for an AP whose uplink is a port the base image configures as
WAN: on first boot it removes `network.wan`/`network.wan6` and adds
`trunk_port` to the LAN bridge, so a freshly flashed device answers on its
management address before the next deploy.

```yaml
ap_uplink:
  trunk_port: eth1
```

`trunk_port` is the OpenWrt interface name of the uplink port. If the LAN device
name cannot be resolved, the script appends the port to `@device[0]`. A later
network-configuration run on the device may replace this first-boot setting.

## Packages

`packages` is the operator's list passed to ImageBuilder. Prefix a name with `-`
to remove it from the base image (for example `-dnsmasq` + `dnsmasq-full`).
Duplicate entries are deduplicated; adding and removing the same package is a
hard error.

The `statistics` module owns its packages: it removes any
`luci-app-statistics` / `collectd-mod-*` entries from this list and adds the
set matching the enabled features. Listing them here is harmless.

The LuCI package-manager translation is explicit too:
`luci-i18n-package-manager-zh-cn` on 24.10+ (APK), `luci-i18n-opkg-zh-cn` on
older releases.

To resize a rootfs on the device, include `e2fsprogs` (`resize2fs`), `parted`,
and `fdisk` in `packages`.

### Router prerequisites

A variant with `role: router` merges the committed
`inventory/group_vars/all/router_requirements.yml` into its package list:
Python, the Ansible transfer/TLS packages, firewall4 (with the `nftables-json`
userland), PPPoE, dnsmasq-full, wpad, LuCI and the kmods the router slices
(SQM, honk, openNDS) need. The file is the single source of truth; do not repeat
those entries per variant. A router variant may still remove a package
explicitly, but removing a required one fails the conflict check.

The list is verified at build time: after the image is fetched, the role checks
the generated `.manifest` and fails the build when a required package is
missing. This catches a target whose feed lacks a kmod or a package that an
ImageBuilder dependency no longer pulls. List concrete package names: the
manifest records the installed provider, so a virtual name such as `nftables`
(provided by `nftables-json`) cannot be verified. A non-router variant (`ap`,
`generic`) does not inherit the list.

The example's `main` variant is a router and only lists its own additions; the
shared set lives in the requirements file. Keep this list identical to the
`openwrt-source-builder-iac` copy: both projects build the same router image, and
the two repositories cannot read each other in CI.

### uhttpd and its Lua plugin

`uhttpd` loads its modules (`uhttpd-mod-lua`, `uhttpd-mod-ubus`, ...) into its
own process, so the core and every module must come from one feed snapshot. List
`uhttpd` and every `uhttpd-mod-*` the image needs in `packages` so they are
present and built together; when the release base lags the feed, `apk add` does
not upgrade the installed core and the build log warns about the mixed versions.
The router project's monitoring slice upgrades the whole set at deploy time
before it uses the Lua plugin, so a lagging base is survivable, but an image
built from the current feed snapshot needs no such repair.

### Ansible management

To let Ansible manage the built router with Python-based modules, include these
packages:

| Package | Purpose |
|---------|---------|
| `python3` | Full Python 3 + standard library (pulls `python3-light`, `python3-openssl`, `python3-urllib`, `python3-email`, `python3-logging`, `python3-ctypes`, ...) — the target interpreter for Ansible modules |
| `ca-bundle` | CA certificates for HTTPS/TLS verification (`get_url`, `uri`, feed downloads) |
| `openssh-sftp-server` | SFTP subsystem for Ansible's file transfer |
| `rsync` | `synchronize` module |

Optional, depending on the modules you use: `python3-cryptography` (crypto
modules), `git` (git module), `unzip`/`tar` (unarchive), `python3-pip` (pip
module). If flash is tight, `python3-light` plus the specific `python3-*`
subpackages (`python3-openssl`, `python3-urllib`, `python3-email`,
`python3-logging`) is a smaller alternative to the full `python3`.

`curl`, `vim-full`, `diffutils`, `bind-dig`, `nping`, `conntrack`, and `tcpdump`
are diagnostics; they are useful but not required by Ansible.

## Network

The `network` block configures LAN only; WAN (DHCP/PPPoE) is configured after
first boot. It replaces the former `main-router` / `bypass-router` / `ap` /
`pppoe` modules.

```yaml
network:
  lan_ip: 192.0.2.1/24
  gateway: ""
  dns: []
  dhcp: true
```

| Key | Meaning |
|-----|---------|
| `lan_ip` | LAN static address (CIDR); empty ⇒ unchanged |
| `gateway` | LAN gateway; empty ⇒ unchanged (main router) |
| `dns` | LAN DNS list; empty ⇒ unchanged |
| `dhcp` | `false` disables the LAN DHCP server (AP/bypass); `true` leaves it on |

- **Main router**: set `lan_ip`, keep `gateway`/`dns` empty and `dhcp: true`.
- **AP / bypass router**: set `lan_ip`, `gateway`, `dns`, and `dhcp: false`.

## System

The `system` module sets the hostname, timezone, and zonename. The hostname
default is empty (keep the base image hostname); the timezone/zonename defaults
are `CST-8` / `Asia/Shanghai`.

```yaml
system:
  hostname: "openwrt-main"
  timezone: "CST-8"
  zonename: "Asia/Shanghai"
```

When the block is present, the module renders `etc/uci-defaults/91-system`. The
log levels (`conloglevel` / `cronloglevel`) are intentionally not part of the
build: the image keeps the base image's defaults and they can be adjusted after
boot.

## Statistics

The `statistics` module configures collectd/LuCI statistics; the collected
interfaces come from `interfaces`.

```yaml
statistics:
  interfaces: [br-lan, eth1]
  sensors: true
  irq: true
  rrd_timespans: [2hour, 1day, 1week, 1month, 1year]
```

| Key | Default | Meaning |
|-----|---------|---------|
| `interfaces` | `[]` | Interfaces collected by the interface plugin; empty disables it |
| `sensors` | `false` | Enable hardware sensors (`collectd-mod-sensors`) |
| `irq` | `false` | Enable IRQ statistics (`collectd-mod-irq`) |
| `rrd_timespans` | `[2hour, 1day, 1week, 1month, 1year]` | RRD history spans |

The `statistics` module installs its packages (and removes any duplicate
entries from `packages`): `luci-app-statistics` is always added, plus
`collectd-mod-sensors` when `sensors` is true and `collectd-mod-irq` when `irq`
is true.

RRD stands for **Round Robin Database**: a fixed-size circular time-series store
that RRDtool writes and LuCI graphs. RRD data writes to flash; enable it only if
you need the graphs.

## Custom overlay

For anything not covered by a module, set `custom_overlay_root` next to
`build_variants` in the machine's `host_vars/main.yml`. It names the control-node
directory that holds one overlay per variant; the role copies
`<root>/<variant name>` over the image rootfs **after** the module overlays, so it
can add files or override module files:

```yaml
custom_overlay_root: "{{ inventory_dir }}/custom/{{ inventory_hostname }}"
```

The per-variant subdirectory is derived by the role. Variant data must not
reference the build loop: `build_variant` exists only while `build.yml` loops the
variants, and `validate-knobs` renders the machine's data outside that loop.

Layout (per machine and variant; `inventory/custom/` is gitignored):

```text
inventory/custom/<machine>/<variant>/
├── etc/uci-defaults/90-custom     # chmod +x; runs on first boot
└── etc/config/...                 # plain files copied verbatim
```

Example `etc/uci-defaults/90-custom`:

```sh
#!/bin/sh
uci set system.@system[0].hostname='custom-router'
uci set network.lan.domain='example.lan'
uci commit system
uci commit network
```

The role preserves file modes, so `chmod +x` the uci-defaults script. Use a
separate directory per variant when the values differ. To point one variant at a
directory outside `<root>/<name>`, set that variant's `custom_overlay` to an
absolute path; an empty value falls back to the root. Custom files may contain
secrets; keep `inventory/custom/` out of version control.

For a reusable feature, add a module to the role instead (`module_names` +
`files/overlay/<name>` or `templates/overlay/<name>`); `custom_overlay` and
`custom_overlay_root` are for operator-specific one-offs.

## Administration

The `administration` module renders the LuCI Administration settings:

```yaml
administration:
  root_password: ""     # empty = keep the system default; setting it bakes a secret
  ssh:
    interface: ""       # empty = listen on all; e.g. "lan"
    port: ""            # empty = default 22; e.g. "22"
```

- `root_password`: optional **initial** root password; the first-boot script
  sets it once, and you change it after login. Setting it bakes that initial
  password into the image; leave it empty to keep the system default.
- `ssh.interface`: binds dropbear to that interface (`DirectInterface`);
  empty keeps the system default.
- `ssh.port`: sets `dropbear.Port`; empty keeps the default (22).

## Mirrors

One knob, off by default (official OpenWrt sources). `mirrors.openwrt` is a
complete base URL — scheme, host and the mirror's OpenWrt path — e.g.
`https://mirrors.tuna.tsinghua.edu.cn/openwrt`.

| Knob | Effect |
|------|--------|
| `mirrors.openwrt: <url>` | rewrites the package repositories to that URL and fetches the ImageBuilder tarball from it; the setup tarball falls back to the official source |

`mirrors.openwrt` applies to release images only. SNAPSHOT images always use the
official `downloads.openwrt.org` source: no mirror carries `snapshots/`, so
`mirrors.openwrt` is ignored for them. A domestic mirror that has not synced a new
release can make a release build fail; turn the mirror off and use the official
source.

The build **host** has two mirror knobs of its own, both empty by default:
`mirrors.docker_registry` (Docker Hub pull-through) and `mirrors.apt`, the
Debian suite root (e.g. `https://mirrors.tuna.tsinghua.edu.cn/debian`) used when
the bootstrap installs host packages. With `mirrors.apt` set, every distro source
definition on the host (`/etc/apt/sources.list` plus the Debian/Ubuntu-archive
keyring `*.list`/`*.sources` entries in `/etc/apt/sources.list.d`, deb822
included) is backed up once as `<file>.bak.bootstrap` and disabled, and the
mirror is rendered to `/etc/apt/sources.list.d/openwrt-image-builder-mirror.list`.
Third-party repositories keep their own definitions.

## Host security (SSH hardening)

`roles/sshd` writes a drop-in under `/etc/ssh/sshd_config.d/` — the running
`sshd_config` is never edited. It runs at the end of `make build` /
`make deploy` (tag `sshd`).

| Knob | Default | Effect |
|------|---------|--------|
| `sshd.permit_root_login` | `"no"` | `no` disables root SSH; `prohibit-password` keeps root reachable by key |
| `sshd.password_authentication` | `false` | Allow password authentication when `true` |
| `sshd.kbd_interactive_authentication` | `false` | Allow keyboard-interactive authentication when `true` |

When password authentication is off, `roles/sshd` requires a key-only login that
survives hardening: the `iac` account's public key
(`users.iac.ssh.public_key`) or, for a root-administered host, root's key
(`users.root.ssh.public_key`) with `sshd.permit_root_login: prohibit-password`.
The role verifies the effective configuration (`sshd -T`), proves a key-only
login from the control node and rolls the drop-in back if either check fails.
Independently, `roles/users` always requires a non-empty
`vault_user_root_pam_password`; `iac` needs either both SSH key paths or a
non-empty `vault_user_iac_pam_password`.

## Firmware secrets

No firmware secrets are baked into the image. The WAN (PPPoE/DHCP) and root
passwords are set after first boot (or by a separate provisioning mechanism), so
the built artifact contains no credentials. There is no per-machine firmware
vault; connection credentials live in each machine's `host_vars/<machine>/vault.yml`.

## Growth path

- **Another machine**: `make prep HOST=<machine> IP=<addr>` and list its
  variants in `host_vars/<machine>/main.yml`.
- **Another variant on a machine**: append an entry to `build_variants` in that
  machine's `main.yml`; no role change.
- **Another target/profile**: change the variant's `imagebuilder_image` (and optionally
  `target_profile`); nothing else changes.
- **A custom module**: add `roles/imagebuilder/files/overlay/<name>/...` (static)
  or `templates/overlay/<name>/...` (templated), add `<name>` to `module_names`
  (presence-based mapping) or `module_flags` (a plain boolean) in
  `roles/imagebuilder/vars/main.yml`, and expose its variant keys. Its packages
  stay explicit in `packages`.
