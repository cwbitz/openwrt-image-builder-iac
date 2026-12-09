#!/usr/bin/env python3
"""Ansible Vault operations through the vault API, not the ansible-vault CLI.

The CLI entry point imports ansible.cli, which imports the SSH agent helper and
therefore the deprecated cryptography DSA module. The vault API in
ansible.parsing.vault does not load the SSH agent, so these operations stay
clean without suppressing warnings.

The vault password file is read from ANSIBLE_VAULT_PASSWORD_FILE (every
consumer's Makefile exports it).

Commands: `view <vault>` prints the plaintext, `encrypt <vault>` encrypts it in
place (mode 0600).
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from ansible.parsing.vault import VaultLib, VaultSecret


def password_file() -> Path:
    value = os.environ.get("ANSIBLE_VAULT_PASSWORD_FILE")
    if not value:
        raise SystemExit("ERROR: ANSIBLE_VAULT_PASSWORD_FILE is not set")
    path = Path(value)
    if not path.exists():
        raise SystemExit(f"ERROR: vault password file not found: {path}")
    return path


def load_vault() -> VaultLib:
    secret = VaultSecret(password_file().read_text(encoding="utf-8").strip().encode())
    return VaultLib([("default", secret)])


def decrypt_data(data: bytes, vault: VaultLib | None = None) -> bytes:
    return (vault or load_vault()).decrypt(data)


def encrypt_data(plaintext: bytes, vault: VaultLib | None = None) -> bytes:
    return (vault or load_vault()).encrypt(plaintext)


def read_decrypted(path: Path, vault: VaultLib | None = None) -> bytes:
    return decrypt_data(Path(path).read_bytes(), vault)


def write_encrypted(path: Path, plaintext: bytes, vault: VaultLib | None = None) -> None:
    path = Path(path)
    path.write_bytes(encrypt_data(plaintext, vault))
    path.chmod(0o600)


def view(path: Path) -> int:
    try:
        sys.stdout.write(read_decrypted(path).decode("utf-8"))
    except Exception as error:  # noqa: BLE001 - the CLI must show a clean error
        print(f"ERROR: could not decrypt {path}: {error}", file=sys.stderr)
        return 1
    return 0


def encrypt(path: Path) -> int:
    try:
        write_encrypted(path, Path(path).read_bytes())
    except Exception as error:  # noqa: BLE001
        print(f"ERROR: could not encrypt {path}: {error}", file=sys.stderr)
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["view", "encrypt"])
    parser.add_argument("vault", type=Path)
    args = parser.parse_args()
    if args.command == "view":
        return view(args.vault)
    return encrypt(args.vault)


if __name__ == "__main__":
    raise SystemExit(main())
