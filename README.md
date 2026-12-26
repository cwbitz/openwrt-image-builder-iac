<div align="center">

# OpenWrt Image Builder IaC

Ansible IaC that builds customized OpenWrt firmware images with the official OpenWrt ImageBuilder running in a Docker container.

Reproducible OpenWrt firmware, built in Docker

[![License](https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square)](LICENSE)
</div>

---

## Overview

One inventory host = one build **machine**; each machine builds one or more
**variants** (one `(target, profile, settings)` each, listed in its `host_vars`).
`make build` builds every variant of every machine, and the artifacts are fetched
back to the control node.

| Layer | Tool | Responsibility |
|-------|------|----------------|
| Build host | **Docker** | runs the official `openwrt/imagebuilder` container |
| Firmware image | **Ansible** (role `imagebuilder`) | module resolution, package passthrough, uci-defaults overlay, container orchestration |
| Operator config | `host_vars/<machine>/main.yml` + `group_vars/builders/main.yml` | per-machine build variants; machine-wide operator overrides (e.g. `users`) |

The control node (where `make` runs) and the build host (the machine running
Docker) are separate LAN machines by default; building on the control node itself
is also possible (`ansible_connection: local`).

## Quick Start

```bash
# 0) Control-node toolchain, collections and dependencies (the single dependency
#    entry point; requires mise or asdf with the pinned .tool-versions):
make install

# 1) Scaffold one config dir per build MACHINE (the dir name must match the
#    inventory host name). Then list its variants in the machine's main.yml.
make prep HOST=builder-1 IP=192.0.2.50
#    (comment-free; builder-1 is added under builder.hosts automatically)
#    -> edit inventory/host_vars/builder-1/main.yml (build_variants)
#    -> add another machine: make prep HOST=builder-2 IP=192.0.2.51

# 2) Secrets: connection secrets go in each machine's vault (already encrypted
#    by prep; the vault password file is created on first use — back it up);
#    no firmware secrets are baked (WAN/root passwords are set after boot).
make edit HOST=builder-1   # per-machine SSH identity vault

# 3) Bootstrap the build machine(s) once (probe iac -> root,
#    provision the 'iac' automation account: password, keys, NOPASSWD sudo).
make bootstrap-accounts

# 4) Build every variant (machines in parallel; connects as 'iac')
make build
make build HOST=builder-1   # or just one machine
make build VARIANT=ap       # or just that variant of each selected machine

# One-shot alternative: bootstrap the accounts, then build every variant
make deploy
```

Each variant is built on its machine under
`~/.cache/openwrt-builder/artifacts/<machine>-<variant>/`, then always fetched to
the control node's
`artifacts/<machine>-<variant>-imagebuilder-<target>-<version-label>-<digest>/targets/<target>/<subtarget>/`,
where `<version-label>` is `v<release>` for a release and `SNAPSHOT` for a
snapshot, and `<digest>` is derived from the variant's build inputs, so a
changed variant never overwrites the previous build's artifacts. The builder
staging and work directories are removed after the build. Use `make info` to
inspect the ImageBuilder image and profile information without building.

## Directory Layout

```
openwrt-image-builder-iac/
├── ansible.cfg                        # canonical Ansible config (repo root == Ansible root)
├── inventory/
│   ├── hosts.yml.example              # builders group: one host per build machine
│   ├── group_vars/
│   │   ├── all/                       # committed project-owned baseline (SSH identity wiring, uid/gid, vault path)
│   │   │   └── router_requirements.yml # packages a role: router image must bake
│   │   └── builders/                  # machine-wide operator overrides (main.yml local-only)
│   │       └── main.yml.example       # operator knob template (main.yml is local-only)
│   └── host_vars/
│       └── example/                   # machine template; real machines gitignored
│           ├── main.yml               # per-machine build variants (build_variants)
│           └── vault.yml.example      # per-machine connection secrets template
├── playbooks/
│   ├── bootstrap.yml                  # probe + provision the service account (make deploy)
│   ├── build.yml                      # build firmware (make build)
│   └── info.yml                       # query ImageBuilder info (make info)
├── roles/imagebuilder/
│   ├── defaults/main.yml              # fallbacks for the per-variant operator knobs
│   ├── vars/main.yml                  # module registry, internals
│   ├── tasks/                         # preflight/modules/setup/packages/overlay/build/info
│   ├── files/overlay/<module>/...     # static uci-defaults overlay
│   └── templates/overlay/<module>/    # templated uci-defaults + build.sh.j2
├── roles/helpers/                     # shared vault/secret + control-node helpers
├── roles/users/                       # account/sudo identity contract
├── roles/sshd/                        # key-only SSH hardening (tag sshd)
├── requirements.yml                   # collections
├── artifacts/                         # fetched firmware (dir tracked; contents gitignored)
├── docs/                              # architecture / configuration / build-pipeline / runbooks
├── .tool-versions                     # pinned control-node toolchain (asdf/mise)
├── Makefile                           # unified orchestration
└── README.md
```

## Makefile Targets

| Command | Purpose |
|---------|---------|
| `make install` | **Sole dependency entry**: ensures the control-node toolchain, collections, `sshpass`, `passlib` and Keychain |
| `make prep HOST=<name>` | Scaffold `group_vars/builders/main.yml` + `host_vars/<name>/` from the examples; add the machine with `IP=<addr>`; `HOST` is implied when the inventory holds one machine |
| `make bootstrap-accounts` | Probe iac → root on every selected machine and create/repair the `iac` automation account |
| `make deploy` | One-click: probe iac → root on every selected machine, provision the automation account, then build every variant (`HOST=<machine>` and `VARIANT=<name>` narrow the selection) |
| `make build` | Build every variant of every machine (ImageBuilder container); refreshes the machines' SSH host keys first (`VARIANT=<name>` builds one variant, `FORCE=1` after a host rebuild) |
| `make info` | Query image/profile information (no build) |
| `make dry-run` | Validate inventory, knobs and build-host reachability without building (`HOST=<machine>`, `TAGS=<tags>`) |
| `make rotate [SECRET...] HOST=<machine>` | Policy-driven rotation (`rotate_policy.yml`); all current keys are `rotate: never`, so it refuses until a key is explicitly made eligible |
| `make set <VAULT>... HOST=<machine>` | Replace eligible vault secrets from a hidden prompt, back up and atomically write the vault, then re-run `bootstrap-accounts`; keys declared `set: manual` (including persistent state) are refused |
| `make vault-init` | One-time: generate the vault password |
| `make edit [HOST=<machine>]` | Edit that machine's connection vault; `HOST` is implied when the inventory holds one machine |
| `make view [HOST=<machine>]` | View one machine's vault, or all (read-only) |
| `make print [HOST=<machine>]` | Print one machine's resolved variables, including decrypted vault values |

`make lint` (syntax-check + `ansible-lint` + the operator-example audit) and
`make test` (the helper unit suite under `tests/`) are **internal** targets
invoked by CI; they are hidden from `make help` but can be run directly.
`make lint` and `make build` also validate the operator knobs against
`inventory/knob_schema.yml` before any change.

## Documentation

- [docs/architecture.md](docs/architecture.md) — model, configuration scope, dependency model, secrets and bootstrap.
- [docs/configuration.md](docs/configuration.md) — inventory & variant schema, modules, packages, mirrors, post-boot credentials.
- [docs/build-pipeline.md](docs/build-pipeline.md) — per-variant pipeline, container orchestration, overlay/uci-defaults, artifacts.
- [docs/runbooks.md](docs/runbooks.md) — operational procedures and troubleshooting.

## License

MIT — see [LICENSE](./LICENSE).
