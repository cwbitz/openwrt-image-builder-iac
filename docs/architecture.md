# Architecture

Design of the ImageBuilder IaC: components, configuration scope, the dependency
model, the secrets model, and how host bootstrap and variant isolation work.

## Components

| Layer | Tool | Responsibility |
|-------|------|----------------|
| Control node | **Ansible** (+ Make) | resolves modules/packages, renders the overlay, orchestrates the container |
| Build host | **Docker** | runs the official `openwrt/imagebuilder` container per variant |
| Build-host security | **Ansible** (roles `users`, `sshd`) | account/key/sudo contract and key-only SSH hardening (password login closed, root SSH off) |
| Operator config | `host_vars/<machine>/main.yml` + `group_vars/builders/main.yml` | per-machine build variants; machine-wide operator overrides |

- **Control node** — where `make` runs. Needs `python`/`ansible-core` (pinned in
  `.tool-versions`), the `community.docker` collection, `openssl`, `sshpass`
  (bootstrap password probe only), `passlib`, and — only as a fallback — Keychain 3.
- **Build host** — a separate machine (by default) running Docker Engine,
  reachable over SSH as the configured identity, with the `docker` Python SDK
  importable by its interpreter. The role preflight asserts the Docker
  CLI/daemon and SDK here.

## Configuration scope

**One inventory host = one build machine.** Each machine builds one or more
**variants** — one `(target, profile, settings)` combination each.

- `inventory/hosts.yml` — the `builders` group; one host per machine, each with its
  own `ansible_host`.
- `inventory/host_vars/<machine>/main.yml` — that machine's `build_variants` list
  (per-variant build config), its machine-wide knobs (`custom_overlay_root`),
  and, next to it, `vault.yml` (that machine's connection secrets).
- `inventory/group_vars/all/main.yml` — the committed project-owned baseline for
  every machine: the flat `ansible_*` connection wiring (`ansible_user`,
  `ansible_password`, `ansible_ssh_private_key_file`, `ansible_become`,
  `ansible_ssh_common_args`) fed by `users.iac.ssh.*` and the vault, the vault
  password mappings, and the per-machine connection vault path. The `users`
  identity contract (root/iac/admin keys and fixed `iac` uid/gid) lives in
  `group_vars/builders/main.yml` (`main.yml.example`).
- `inventory/group_vars/builders/` — machine-wide operator overrides, local-only
  (e.g. `users`, `sshd`).

Committed: `group_vars/all/main.yml`, `host_vars/example/` and the
`group_vars/builders/*.example` templates; the real `group_vars/builders/main.yml`
and `vault*.yml` are local-only.

## Dependency model

- **`make install` is the dependency entry point** used by `lint` and by the
  playbook targets (`build`, `info`, `bootstrap-accounts`, `deploy`, `dry-run`,
  `rotate`) through the internal `run-playbook` helpers; lightweight
  file/vault targets (`prep`, `edit`, `view`, `print`, `test`) do not depend on
  it. In order it ensures: the toolchain (`ensure-toolchain`: python >= 3.8 +
  openssl), `ensure-sshpass`, `ensure-keychain`, `ensure-ansible-collections`,
  `ensure-passlib`. These are internal (`ensure-*`, no help entry) and fail
  loudly — no silent fallbacks.
- The **docker Python SDK is a build-host dependency**, not a control-node one.
  `install` does not install it; `roles/imagebuilder/tasks/preflight.yml` asserts
  it on the target with an actionable message.
- **`sshpass`** is installed with passwordless `apt-get`, else rootless into
  `~/.local/bin/sshpass`; if both fail, `install` exits non-zero. Auto-install is
  Debian-family only.
- **Keychain 3 is a fallback, never a prerequisite.** `install` only guarantees it
  *can* be installed (the pinned GitHub asset is SHA256-verified against
  `keychain.pin` then installed to `~/.local/bin`). Every SSH-consuming target
  runs through the shared `scripts/run-with-ssh-agent.sh` (driven by the
  `SSH_AGENT_*` variables): `agent-fallback` prepares the agent only when
  `agent-needed` finds a key whose permissions OpenSSH would refuse (e.g. `0777`
  on the WSL `/mnt/c` mount), loads the configured keys via
  `playbooks/ssh_agent_load.yml` (stdin escape hatch, gated by
  `AGENT_ALLOW_INSECURE=1` with a warning; a passphrase is not required;
  identities expire after `agent_key_lifetime`, default `8h`), and the runner
  retries once on
  a refused key. Correctly permissioned keys and password auth connect directly,
  with no agent.

## Connection identity and host bootstrap

The `iac` identity keeps `become: false` on purpose: `build`/`info` run as the
unprivileged builder user (Docker group access only), and a `true` value would
force root for those plays (the `ansible_become` variable outranks the play-level
`become: false`), changing artifact ownership. The bootstrap play does not use
that field for escalation — it injects `bootstrap_conn.become`, computed as
“identity != root”.

Normal runs (`build`/`info`) connect as the `iac` automation account; only
`make deploy` probes. The committed `users` identity contract and
`group_vars/all/main.yml` resolve the Ansible connection vars from the shared
vault (`vault_user_<id>_pam_password`) and the non-secret user settings in
`group_vars/builders/main.yml` for every machine.

`make deploy` (once per machine):

1. **Probes** `iac → root → admin` over SSH on every machine (or only the
   machines selected by `HOST=…`) and uses the first identity that
   works on each. The probe runs on the selected builder hosts with
   `connection: local`, so the limit applies to the probe itself.
2. **Creates/repairs** the least-privilege `iac` automation account (fixed
   uid/gid, NOPASSWD sudo, and the `docker` group when present) when that is not
   the probed identity; when it already is `iac`, it only applies the optional
   pubkey/sudo state. This self-heals a deleted/rotated credential.
3. **Sets credentials**: a supplied `users.<id>.ssh.public_key` (control-node
   path) authorizes key auth; `iac`, `root` and the optional `admin` fallback
   also need their `private_key` path for the control-node connection (root may
   instead use its PAM password; admin needs `vault_user_admin_pam_password`
   for password sudo). Otherwise an empty `vault_user_iac_pam_password` is generated
   into the machine's vault under the same name (existing non-empty values are
   never rotated). The `users` role accepts either `iac`'s key pair or a
   non-empty password; the `sshd` role still requires a working key-only login
   when password auth is closed. It optionally provisions the human `admin`
   account when `users.admin.username` is set.
4. **Grants sudo**: NOPASSWD for the automation account, password sudo for the
   human admin. `roles/users` creates its accounts with `update_password:
   on_create`; `bootstrap.yml` preserves an existing admin hash's salt/rounds
   (5000-round default) and uses compare-before-write (`update_password:
   always` on its own task), refusing a divergent vault value instead of
   overwriting another project's password.

The bootstrap is safe to run from either IaC project on a shared machine. It
converges instead of taking the host over:

- the human `admin` account's password is only (re)written when the account is
  new or the existing hash already matches this project's
  `vault_user_admin_pam_password`; a divergence — another project's value, or a
  password set by cloud-init on a re-created machine — fails with an actionable
  message instead of rotating it away from its owner, and a password is never
  auto-generated for an account that already exists;
- `roles/sshd` refuses to overwrite a managed drop-in that carries a different
  policy (`PasswordAuthentication`, `KbdInteractiveAuthentication`,
  `PermitRootLogin`);
- everything else (the `iac` account, its key, the sudoers file, the docker
  registry mirrors) is written to the same paths with the same content, so the
  second project's run reports `changed=0`.

## Secrets model

- **Connection credentials** are per machine and live in that machine's vault
  `inventory/host_vars/<machine>/vault.yml`; the account name and the key paths
  are non-secret and live in `inventory/group_vars/builders/main.yml`.
- **No firmware secrets are baked into the image**: the WAN (PPPoE/DHCP) and root
  passwords are set after first boot; there is no per-machine firmware vault (see
  [configuration](configuration.md)).
- The vault password file lives outside the repo
  (`~/.config/projects/openwrt-image-builder-iac/ansible_vault_password`),
  auto-generated by `make vault-init`; `make prep` scaffolds an encrypted
  `vault.yml` (mode 0600), `make edit` encrypts a legacy plaintext vault before
  editing, and any file rewritten by `deploy` is always encrypted.
- SSH prefers a key (explicit path or agent) then the password, capped at one
  prompt. The private key is never stored in the vault — only its path.
- **The built image carries the secrets it was built with** — treat fetched
  artifacts as sensitive.

## Variant isolation

The inventory host is the machine, so the role appends the variant name to form a
**build id** (`<machine>-<variant>`). The builder-side scratch paths use it:

- builder-side scratch: `{{ build_dir }}/work/<machine>-<variant>` (removed after the build)
- builder-side output: `~/.cache/openwrt-builder/artifacts/<machine>-<variant>` (removed after the build)

The container is named after the image it runs,
`openwrt-ib-<target>-<version-label>`: variants that share an ImageBuilder image
share that name, and the build id travels in the container labels instead. A
machine's variants build sequentially, so the shared name never collides.

The control-node copy is named after the **artifact id** instead, so the folder is
self-describing and two IaC projects that build the same machine with the same
variant name never produce identical folder names:

- `<artifact_id>` = `<machine>-<variant>-imagebuilder-<target>-<version-label>-<digest>`
- control-node copy: `<repo>/artifacts/<artifact_id>`

`<version-label>` is `v<release>` for a release image and `SNAPSHOT` for a
snapshot, so the folder ends with the same kind of token the source-builder uses.
`<digest>` is the first 8 hex characters of a SHA-1 over the variant's
build-defining inputs (image, profile, packages, overlay, firmware name, rootfs
size, disabled services, module settings, network, mirror, force_pull), so an
unchanged variant overwrites its own directory while a changed variant lands
beside the previous build.

`make build` runs machines in parallel (Ansible forks) and a machine's variants
sequentially.
