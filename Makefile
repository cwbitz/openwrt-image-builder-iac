SHELL := /bin/bash

SUPPORTED_MAKE_VARS := ANSIBLE_PYTHON ANSIBLE_VAULT_PASSWORD_FILE ANS_PLAY CURDIR DEPLOY_ARG DEPLOY_GROUP DEPLOY_HOSTS EFFECTIVE_HOST FORCE HELP_TARGETS HOME HOST HOST_ARG HOST_LIMIT HOST_LIST HOST_LITERAL_BAD HOST_SINGLE_GUARD INV IP KEYCHAIN_AGENT KEYCHAIN_ASSET KEYCHAIN_BIN KEYCHAIN_CACHE KEYCHAIN_PIN KEYCHAIN_SHA256 KEYCHAIN_URL KEYCHAIN_VERSION MAKE MAKECMDGOALS MAKEFILE_LIST PLAYBOOK ROTATE_APPLY ROTATE_POSITIONAL ROTATE_SECRETS SECRET SHELL SSHPASS_BIN SSH_AGENT_ENV SSH_AGENT_FORCE SSH_AGENT_LOAD_PLAYBOOK SSH_AGENT_PREPARE SSH_AGENT_PROBE SSH_AGENT_RUN TAGS TAGS_ARG VARIANT VAULT_CLI VAULT_PASSWORD_HINT VAULT_PATH VAULT_PYTHON comma mktemp secret v
UNKNOWN_MAKE_VARS := $(filter-out $(SUPPORTED_MAKE_VARS),$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(v))))
ifneq ($(UNKNOWN_MAKE_VARS),)
$(error unsupported variable(s): $(UNKNOWN_MAKE_VARS))
endif

FORCE ?=
.DEFAULT_GOAL := help

ANS_PLAY := ansible-playbook
INV      := inventory/hosts.yml
# Connection secrets are per machine (inventory/host_vars/<machine>/vault.yml).
# HOST selects one. Keep the default path in sync with `vault_file` in
# inventory/group_vars/all/main.yml.
EFFECTIVE_HOST = $(if $(HOST),$(HOST),$(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=list(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}); print(h[0] if len(h)==1 else "")'))
VAULT_PATH  = $(if $(EFFECTIVE_HOST),inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml,)

TAGS ?=
VARIANT ?=

export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/openwrt-image-builder-iac/ansible_vault_password
ANSIBLE_PYTHON := $(or $(ANSIBLE_PYTHON),$(shell $(CURDIR)/scripts/ansible-python.sh))
VAULT_PYTHON := $(ANSIBLE_PYTHON)
VAULT_CLI := $(VAULT_PYTHON) $(CURDIR)/scripts/vault.py

IP                ?=

comma := ,
HOST_LITERAL_BAD = $(strip $(findstring *,$(HOST))$(findstring ?,$(HOST))$(findstring [,$(HOST))$(findstring ],$(HOST))$(findstring !,$(HOST))$(findstring :,$(HOST)))
$(if $(HOST_LITERAL_BAD),$(error HOST must be comma-separated literal host names (no Ansible pattern syntax); got '$(HOST)'))
$(if $(word 2,$(HOST)),$(error HOST must be comma-separated literal host names (no spaces); got '$(HOST)'))
HOST_LIST = $(strip $(subst $(comma), ,$(HOST)))
HOST_LIMIT = $(if $(HOST),$(HOST):localhost,)
HOST_ARG   = $(if $(HOST_LIMIT),--limit '$(HOST_LIMIT)',)
HOST_SINGLE_GUARD = test "$$(printf '%s' '$(HOST_LIST)' | wc -w)" -le 1 || { echo "ERROR: this target needs exactly one HOST; got '$(HOST)'." >&2; exit 2; }
DEPLOY_GROUP := builders
DEPLOY_HOSTS  = $(if $(HOST),$(HOST),$(shell python3 $(CURDIR)/scripts/deploy_hosts.py $(INV) $(DEPLOY_GROUP) 2>/dev/null))
DEPLOY_ARG    = $(if $(DEPLOY_HOSTS),--limit '$(DEPLOY_HOSTS):localhost',)
TAGS_ARG   = $(if $(TAGS),--tags $(TAGS),)

$(foreach v,HOST IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))


VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.

SSHPASS_BIN ?= $(HOME)/.local/bin/sshpass

KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/openwrt-image-builder-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

export ANSIBLE_CONFIG ?= ansible.cfg

SSH_AGENT_ENV   ?= $(HOME)/.cache/iac/ssh-agent.env
SSH_AGENT_RUN   ?= $(CURDIR)/scripts/run-with-ssh-agent.sh
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := playbooks/ssh_agent_load.yml

SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c "import json,os,sys; vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(p) for h in vs.values() for u in (h.get('users') or {}).values() for p in [((u.get('ssh') or {}).get('private_key') or '')] if p}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

define SSH_AGENT_PREPARE
	@set -e; \
	mkdir -p "$$(dirname "$(SSH_AGENT_ENV)")"; \
	rm -f "$(SSH_AGENT_ENV)"; \
	if [ -n "$${SSH_AUTH_SOCK:-}" ] && ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: reusing loaded agent"; \
		echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; exit 0; \
	fi; \
	if [ "$(SSH_AGENT_FORCE)" != "1" ] && ! $(SSH_AGENT_PROBE); then \
		echo "ssh-agent: not needed (keys usable or password auth)"; exit 0; \
	fi; \
	echo "ssh-agent: starting Keychain and loading keys"; \
	eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"; \
	echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)
endef

.PHONY: help install vault-init prep edit view print dry-run \
        bootstrap-accounts info build deploy
.PHONY: ensure-toolchain ensure-sshpass ensure-keychain ensure-ansible-collections \
        ensure-passlib keychain-fetch verify-keychain-pin run-playbook \
        run-build-playbook agent-needed agent-fallback agent-ensure agent-load \
        agent-check lint

HELP_TARGETS := install prep edit view rotate set \
                info deploy dry-run print \
                help

help: ## Show this help
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk -v order="$(HELP_TARGETS)" 'BEGIN { FS = ":.*?## "; n=split(order, a, " "); for (i=1;i<=n;i++) rank[a[i]]=i } \
		/^[a-zA-Z0-9_-]+:.*?## / { if ($$1 in rank) desc[$$1]=$$2 } \
		END { for (i=1;i<=n;i++) { t=a[i]; if (t in desc) printf "  \033[36m%-25s\033[0m %s\n", t, desc[t] } }' \
		$(MAKEFILE_LIST)
	@printf '\n'
install: ensure-toolchain ensure-sshpass ensure-keychain ensure-ansible-collections ensure-passlib ## Install the pinned toolchain, Ansible collections and control-node dependencies

prep: vault-init ## Scaffold a build machine: inventory entry and host_vars pair; HOST=<machine>, IP=<address>, FORCE=1 overwrites
	@$(HOST_SINGLE_GUARD); test -n "$(EFFECTIVE_HOST)" || { echo "ERROR: HOST=<machine> is required ($(INV) does not hold exactly one machine), e.g. make prep HOST=builder-1 IP=192.0.2.10" >&2; exit 1; }
	@[ -e $(INV) ] || { python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines $(INV).example $(INV); echo "created $(INV) (comments and blank lines stripped)"; }
	@[ -e inventory/group_vars/builders/main.yml ] || { python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/group_vars/builders/main.yml.example inventory/group_vars/builders/main.yml; echo "created inventory/group_vars/builders/main.yml (comments and blank lines stripped)"; }
	@install -d -m 0700 inventory/host_vars/$(EFFECTIVE_HOST)
	@[ -e inventory/host_vars/$(EFFECTIVE_HOST)/main.yml ] || python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/main.yml inventory/host_vars/$(EFFECTIVE_HOST)/main.yml
	@[ -e inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml ] || { \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/vault.yml.example inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml; \
		chmod 600 inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml; }
	@if [ -f inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml ] && ! head -c 16 inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml | grep -q 'ANSIBLE_VAULT'; then \
		$(VAULT_CLI) encrypt inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml >/dev/null; \
		echo "encrypted inventory/host_vars/$(EFFECTIVE_HOST)/vault.yml"; \
	fi
	@python3 $(CURDIR)/scripts/ensure_inventory_host.py $(INV) "$(EFFECTIVE_HOST)" --group builders --ansible-host "$(IP)" $(if $(FORCE),--force)
	@echo "scaffolded inventory/host_vars/$(EFFECTIVE_HOST)/ (machine registered under the builders group; edit build_variants[] in main.yml, then: make edit HOST=$(EFFECTIVE_HOST))"

bootstrap-accounts: rebuild-reset hostkeys ## Create or repair the iac automation account; HOST=<machine>, TAGS=<tags>, FORCE=1 after a rebuild
	@test -f $(INV) || { \
		echo "ERROR: $(INV) not found — copy $(INV).example and fill it in."; exit 1; }
	@hosts="$(DEPLOY_HOSTS)"; test -n "$$hosts" || { echo "ERROR: every machine is is_test_host: true; pass HOST=<machine> to target a test machine deliberately." >&2; exit 1; }; \
	$(MAKE) --no-print-directory run-playbook PLAYBOOK=playbooks/bootstrap.yml HOST="$$hosts"

vault-init:
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD_FILE))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD_FILE) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD_FILE); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD_FILE); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD_FILE) (BACK IT UP in a password manager)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD_FILE))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }
	@f=""; \
	for c in $$(find inventory -type f -name 'vault*.yml' 2>/dev/null); do \
		if head -c 16 "$$c" | grep -q 'ANSIBLE_VAULT'; then f="$$c"; break; fi; \
	done; \
	if [ -n "$$f" ]; then \
		$(VAULT_CLI) view "$$f" >/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	fi

edit: vault-init ## Edit a machine's connection vault, keys sorted; HOST=<machine>
	@$(HOST_SINGLE_GUARD); set -e; \
	p="$(VAULT_PATH)"; \
	if [ -z "$$p" ]; then \
		echo "ERROR: cannot determine the host (several machines in the inventory); pass HOST=<machine>." >&2; \
		exit 1; \
	fi; \
	if [ ! -f "$$p" ]; then \
		echo "No such vault file: $$p" >&2; \
		if [ -f "$$p.example" ]; then \
			echo "Create it from the template: cp $$p.example $$p && chmod 600 $$p" >&2; \
		fi; \
		exit 1; \
	fi; \
	if grep -q 'ANSIBLE_VAULT' "$$p"; then :; else \
		echo "Encrypting plaintext $$p before editing..."; \
		$(VAULT_CLI) encrypt "$$p" >/dev/null; \
	fi; \
	$(VAULT_PYTHON) $(CURDIR)/scripts/edit_vault.py "$$p"

view: vault-init ## Print one machine's connection vault, or every vault without HOST
	@set -e; \
	files="$(VAULT_PATH)"; \
	if [ -z "$$files" ]; then \
		files="$$(ls -1d inventory/host_vars/*/vault.yml 2>/dev/null | grep -v '/example/' || true)"; \
	fi; \
	if [ -z "$$files" ]; then \
		echo "(no machine vaults yet; run: make prep HOST=<machine>)" >&2; \
		exit 0; \
	fi; \
	for p in $$files; do \
		if [ ! -f "$$p" ]; then echo "(missing) $$p"; continue; fi; \
		printf '\n\033[1m== %s ==\033[0m\n' "$$p"; \
		if grep -q 'ANSIBLE_VAULT' "$$p"; then \
			$(VAULT_CLI) view "$$p" \
				|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
		else cat "$$p"; fi; \
	done

.PHONY: test
test:
	pytest -q tests

lint: install vault-init validate-knobs
	@for p in playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check "$$p" || exit 1; \
	done
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ansible-lint -c .ansible-lint .; \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi
	yamllint .
	shellcheck scripts/*.sh
	python3 scripts/audit_example_knobs.py
	python3 scripts/rotate_vault.py --check-policy rotate_policy.yml
	python3 scripts/check_host_keys.py
	python3 scripts/check_repo_privacy.py
	python3 scripts/check_script_modes.py
	gitleaks dir . --config .gitleaks.toml --no-banner --redact

.PHONY: rebuild-reset
rebuild-reset:
	@if [ -n "$(FORCE)" ]; then \
		echo "FORCE=1: a changed host key will be accepted, cached facts and generated state are dropped"; \
		echo "           delete host-returned secrets from vault.yml (tokens, setup keys) before the first run"; \
		rm -rf .cache/facts; \
	fi

.PHONY: hostkeys
hostkeys: vault-init
	@set -e; \
	nh="$(HOME)/.ssh/known_hosts"; mkdir -p "$$(dirname "$$nh")"; tmp=$$(mktemp); targets=$$(mktemp); tsv=$$(mktemp); pub=$$(mktemp); oldl=$$(mktemp); kept=$$(mktemp); types=$$(mktemp); failures=0; \
	trap 'rm -f "$$tmp" "$${tmp}.old" "$$targets" "$$tsv" "$$pub" "$$oldl" "$$kept" "$$types"' EXIT; \
	if [ -f "$$nh" ]; then cp "$$nh" "$$tmp"; else : > "$$tmp"; fi; \
	$(ANS_PLAY) -i $(INV) playbooks/host_keys.yml -e host_keys_out="$$targets" -e host_keys_hosts='$(DEPLOY_HOSTS)' >/dev/null; \
	python3 -c 'import json,sys; [print("{}\t{}\t{}".format(t["name"],t["host"],t["port"])) for t in json.load(open(sys.argv[1]))]' "$$targets" > "$$tsv"; \
	mv "$$tsv" "$$targets"; \
	test -s "$$targets" || { echo "ERROR: no hosts resolved from the inventory; if every machine is is_test_host: true, pass HOST=<machine> to target one deliberately." >&2; exit 1; }; \
	while IFS=$$'\t' read -r name host port; do \
		[ -n "$$name" ] || continue; \
		echo "host key: $$name ($$host:$$port)"; \
		keys=""; \
		for attempt in 1 2 3 4 5; do \
			keys="$$(ssh-keyscan -T 5 -t rsa,ecdsa,ed25519 -p "$$port" "$$host" 2>/dev/null | awk '$$2 ~ /^(ssh|ecdsa)-/')" || true; \
			[ -n "$$keys" ] && break; \
			[ "$$attempt" -eq 5 ] || sleep 2; \
		done; \
		if [ -z "$$keys" ]; then \
			echo "ERROR: ssh-keyscan returned no host key for $$host:$$port; entry left unchanged" >&2; failures=1; continue; \
		fi; \
		if [ "$$port" = "22" ]; then key="$$host"; else key="[$$host]:$$port"; fi; \
		ssh-keygen -F "$$key" -f "$$tmp" 2>/dev/null | awk '!/^#/ && NF' > "$$oldl" || true; \
		printf '%s\n' "$$keys" | awk 'NF && !seen[$$2" "$$3]++ {print $$2" "$$3}' > "$$pub"; \
		ssh-keygen -lf "$$pub" 2>/dev/null | sed 's/^/  fingerprint: /' >&2 || true; \
		printf '%s\n' "$$keys" | awk 'NF {print $$2}' | sort -u > "$$types"; \
		changed=$$(awk 'NR==FNR {old[$$1]=$$2; next} ($$1 in old) && old[$$1] != $$2 {print $$1}' <(awk '!/^#/ && NF {print $$2" "$$3}' "$$oldl") <(printf '%s\n' "$$keys" | awk 'NF {print $$2" "$$3}') | sort -u); \
		if [ -n "$$changed" ] && [ "$(FORCE)" != "1" ]; then \
			echo "ERROR: host key changed for $$key; verify the fingerprint, then re-run with FORCE=1" >&2; failures=1; continue; \
		fi; \
		if [ -n "$$changed" ]; then \
			echo "  changed: replacing the recorded key" >&2; \
		fi; \
		awk 'NR==FNR {t[$$1]=1; next} !/^#/ && NF && !($$2 in t)' "$$types" "$$oldl" > "$$kept"; \
		ssh-keygen -R "$$key" -f "$$tmp" >/dev/null 2>&1 || true; \
		cat "$$kept" >> "$$tmp"; \
		printf '%s\n' "$$keys" | awk 'NF && !seen[$$2" "$$3]++' >> "$$tmp"; \
	done < "$$targets"; \
	chmod 600 "$$tmp"; mv "$$tmp" "$$nh"; \
	[ "$$failures" -eq 0 ] || { echo "some host keys were not refreshed; known_hosts updated for the rest" >&2; exit 1; }; \
	echo "host keys refreshed in $$nh"


dry-run: validate-knobs agent-fallback ## Check the inventory, knobs and build-host reachability without building; HOST=<machine>
	@test -f $(INV) || { echo "ERROR: $(INV) not found — copy $(INV).example and fill it in."; exit 1; }
	@test -n "$(DEPLOY_HOSTS)" || { echo "ERROR: every machine is is_test_host: true; pass HOST=<machine> to target a test machine deliberately." >&2; exit 1; }
	@$(MAKE) --no-print-directory run-playbook PLAYBOOK=playbooks/preflight_managed_hosts.yml HOST="$(DEPLOY_HOSTS)"
	@$(SSH_AGENT_RUN) ansible -i $(INV) $(DEPLOY_ARG) -m ansible.builtin.ping builders

print: vault-init ## Print one machine's resolved variables, including decrypted vault values; HOST=<machine>
	@test -f $(INV) || { echo "ERROR: $(INV) not found — copy $(INV).example and fill it in."; exit 1; }
	@$(HOST_SINGLE_GUARD); \
	machine="$(EFFECTIVE_HOST)"; \
	test -n "$$machine" || { echo "ERROR: HOST is required when the inventory holds several machines." >&2; exit 1; }; \
	echo "Resolved machine: $$machine"; \
	ansible-inventory -i $(INV) --host "$$machine" --yaml

info: ## Query ImageBuilder image and profile details without building; HOST=<machine>, TAGS=<tags>
	@test -f $(INV) || { \
		echo "ERROR: $(INV) not found — copy $(INV).example and fill it in."; exit 1; }
	@log=$$(mktemp); spin=""; \
	trap 'rm -f "$$log"; [ -n "$$spin" ] && kill "$$spin" 2>/dev/null' EXIT INT TERM; \
	if [ -t 2 ]; then \
		( frames='|/-'; i=0; while :; do printf '\r%s Querying ImageBuilder info' "$${frames:$$i:1}" >&2; i=$$(( (i+1) % 3 )); sleep 0.15; done ) & \
		spin=$$!; \
	else \
		printf 'Querying ImageBuilder info\n' >&2; \
	fi; \
	ANSIBLE_STDOUT_CALLBACK=info_format \
	ANSIBLE_CALLBACK_PLUGINS=$(CURDIR)/callback_plugins \
	ANSIBLE_CALLBACKS_ENABLED=info_silent \
	$(MAKE) --no-print-directory run-playbook PLAYBOOK=playbooks/info.yml >"$$log" 2>&1; \
	rc=$$?; \
	if [ -n "$$spin" ]; then kill "$$spin" 2>/dev/null; wait "$$spin" 2>/dev/null; printf '\r\033[K' >&2; fi; \
	cat "$$log"; \
	exit $$rc

build: validate-knobs hostkeys ## Build the configured firmware variants; HOST=<machine>, VARIANT=<name>, TAGS=<tags>, FORCE=1 after a rebuild
	@test -f $(INV) || { \
		echo "ERROR: $(INV) not found — copy $(INV).example and fill it in."; exit 1; }
	@hosts="$(DEPLOY_HOSTS)"; test -n "$$hosts" || { echo "ERROR: every machine is is_test_host: true; pass HOST=<machine> to target a test machine deliberately." >&2; exit 1; }; \
	$(MAKE) --no-print-directory run-build-playbook HOST="$$hosts" VARIANT="$(VARIANT)"

deploy: bootstrap-accounts build ## Create the iac account, then build every variant; HOST=<machine>, VARIANT=<name>, TAGS=<tags>, FORCE=1 after a rebuild; skips is_test_host: true machines unless HOST is given

agent-needed: vault-init
	@$(SSH_AGENT_PROBE)

agent-fallback: ensure-keychain
	$(SSH_AGENT_PREPARE)

agent-ensure: ensure-keychain
	$(SSH_AGENT_PREPARE)
agent-ensure: SSH_AGENT_FORCE := 1

agent-load: install vault-init
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)

agent-check: install vault-init
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load the connection keys with: make agent-load"; \
		exit 1; \
	fi

ensure-toolchain:
	@command -v python3 >/dev/null 2>&1 || { \
		echo "ERROR: python3 not found on the control node."; exit 1; }
	@python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 1)' \
		|| { echo "ERROR: python3 >= 3.8 required; found $$(python3 --version 2>&1)."; exit 1; }
	@command -v openssl >/dev/null 2>&1 \
		|| { echo "ERROR: openssl is required (secret generation). Install it."; exit 1; }
	@echo "toolchain: python3 $$(python3 --version 2>&1 | awk '{print $$2}'), openssl $$(openssl version | awk '{print $$2}')"

ensure-sshpass:
	@set -e; \
	if command -v sshpass >/dev/null 2>&1 || [ -x "$(SSHPASS_BIN)" ]; then \
		echo "sshpass: present"; exit 0; \
	fi; \
	if sudo -n true >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then \
		echo "sshpass: installing via sudo apt-get..."; \
		if sudo -n apt-get install -y sshpass; then exit 0; fi; \
		echo "sshpass: sudo install failed — trying a rootless install..."; \
	fi; \
	echo "sshpass: installing rootless into $(dir $(SSHPASS_BIN))..."; \
	if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then \
		echo "ERROR: cannot auto-install sshpass (apt-get/dpkg-deb not found)." >&2; \
		echo "  Install sshpass manually, or use key-only bootstrap credentials" >&2; \
		echo "  (users.iac.ssh.private_key / users.root.ssh.private_key)." >&2; \
		exit 1; \
	fi; \
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; cd "$$tmp"; \
	apt-get download sshpass >/dev/null 2>&1 || { \
		echo "ERROR: failed to download the sshpass package." >&2; \
		echo "  Install sshpass manually, or use key-only bootstrap credentials." >&2; \
		exit 1; }; \
	dpkg-deb -x sshpass_*.deb root; \
	mkdir -p "$(dir $(SSHPASS_BIN))"; \
	install -m 0755 root/usr/bin/sshpass "$(SSHPASS_BIN)"; \
	echo "sshpass installed: $(SSHPASS_BIN)"

ensure-passlib:
	@set -e; \
	py="$(ANSIBLE_PYTHON)"; [ -n "$$py" ] || py=$$(command -v python3); \
	if "$$py" -c 'import passlib' >/dev/null 2>&1; then \
		echo "passlib: present ($$py)"; exit 0; \
	fi; \
	if "$$py" -m pip install --quiet passlib >/dev/null 2>&1; then \
		echo "passlib: installed with pip ($$py)"; exit 0; \
	fi; \
	echo "passlib: pip unavailable for $$py — using the rootless deb fallback..."; \
	if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then \
		echo "ERROR: cannot auto-install passlib (apt-get/dpkg-deb not found)." >&2; \
		echo "  Install python3-passlib with pip or your package manager." >&2; \
		exit 1; \
	fi; \
	dest=$$("$$py" -c "import sys,site; print(site.getsitepackages()[0] if sys.prefix != sys.base_prefix else site.getusersitepackages())"); \
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; cd "$$tmp"; \
	apt-get download python3-passlib >/dev/null 2>&1 || { \
		echo "ERROR: failed to download the python3-passlib package." >&2; \
		echo "  Install python3-passlib with pip or your package manager." >&2; \
		exit 1; }; \
	dpkg-deb -x python3-passlib_*.deb root; \
	mkdir -p "$$dest"; \
	cp -a root/usr/lib/python3/dist-packages/passlib "$$dest/"; \
	echo "passlib installed: $$dest/passlib"

ensure-ansible-collections:
	@ansible-galaxy collection install -r requirements.yml 

keychain-fetch:
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -f "$(KEYCHAIN_ASSET)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c - >/dev/null 2>&1; then \
		exit 0; \
	fi; \
	echo "downloading keychain $(KEYCHAIN_VERSION)..."; \
	if ! curl -fsSL -o "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_URL)"; then \
		rm -f "$(KEYCHAIN_ASSET).tmp"; \
		echo "ERROR: failed to download keychain v$(KEYCHAIN_VERSION)." >&2; \
		echo "  Download it manually from:" >&2; \
		echo "    $(KEYCHAIN_URL)" >&2; \
		echo "  save it to $(KEYCHAIN_ASSET) and re-run." >&2; \
		exit 1; \
	fi; \
	mv "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_ASSET)"

verify-keychain-pin: keychain-fetch
	@set -e; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c - >/dev/null \
		|| { echo "ERROR: keychain asset checksum mismatch: $(KEYCHAIN_ASSET)" >&2; \
		     echo "  Remove it and re-run, or download it manually from $(KEYCHAIN_URL)." >&2; \
		     exit 1; }; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

ensure-keychain: verify-keychain-pin
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain:  present (v$(KEYCHAIN_VERSION), $(KEYCHAIN_BIN))"; \
	else \
		mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
		install -m 0755 "$(KEYCHAIN_ASSET)" "$(KEYCHAIN_BIN)"; \
		echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"; \
	fi

run-playbook: install vault-init agent-fallback
	@$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) $(PLAYBOOK) $(HOST_ARG) $(TAGS_ARG) 

run-build-playbook: install vault-init agent-fallback
	@ANS_PLAY="$(ANS_PLAY)" INV="$(INV)" SSH_AGENT_RUN="$(SSH_AGENT_RUN)" \
		BUILD_LIMIT="$(HOST_LIMIT)" BUILD_TAGS="$(TAGS)" \
		BUILD_VARIANT="$(VARIANT)" $(CURDIR)/scripts/run-build.sh

.PHONY: validate-knobs
validate-knobs: vault-init
	@if [ -f $(INV) ]; then $(ANS_PLAY) -i $(INV) playbooks/validate_knobs.yml; else echo "validate-knobs: $(INV) missing, skipped"; fi

SECRET ?=
ROTATE_POSITIONAL := $(filter-out rotate,$(MAKECMDGOALS))
ROTATE_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(ROTATE_POSITIONAL))
ifneq ($(filter rotate,$(MAKECMDGOALS)),)
$(foreach secret,$(ROTATE_POSITIONAL),$(eval $(secret):; @:))
endif
ROTATE_APPLY := deploy
POLICY := rotate_policy.yml

.PHONY: rotate
rotate: vault-init ## Rotate eligible vault secrets per rotate_policy.yml; make rotate <SECRET>... HOST=<host> (default: all eligible)
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: rotate needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/rotate_vault.py "inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		$(if $(ROTATE_SECRETS),--keys "$(ROTATE_SECRETS)") \
		--apply "$(MAKE) --no-print-directory $(ROTATE_APPLY) HOST=$$host"

SET_APPLY := bootstrap-accounts
SET_POSITIONAL := $(if $(filter set,$(MAKECMDGOALS)),$(filter-out set,$(MAKECMDGOALS)),)
SET_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(SET_POSITIONAL))
ifneq ($(filter set,$(MAKECMDGOALS)),)
$(foreach secret,$(SET_POSITIONAL),$(eval $(secret):; @:))
endif

.PHONY: set
set: vault-init ## Set vault secrets from hidden input, then apply; make set <VAULT>... HOST=<host>
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: set needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/set_vault_secret.py "inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		--keys "$(SET_SECRETS)" \
		--apply "$(MAKE) --no-print-directory $(SET_APPLY) HOST=$$host"
