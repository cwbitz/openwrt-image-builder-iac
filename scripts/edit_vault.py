#!/usr/bin/env python3
"""Edit an encrypted vault file without losing secrets written meanwhile.

The vault is decrypted and re-encrypted through `vault.py` (the Ansible vault
API), never through the ansible-vault CLI.

A deploy can write a generated secret while the editor is open, so this tool
fingerprints the encrypted file before the edit, decrypts it into a private temp
file, and refuses the save when the file changed in the meantime (keeping the
edited text for a manual merge instead).

A successful save sorts the top-level keys alphabetically
(`sort_vault_keys.py` semantics), verifies the sorted text line by line,
decrypts the encrypted result back to prove it round-trips, and only then
replaces the vault atomically.

Usage: edit_vault.py <vault.yml> [--editor CMD]
Exit:  0 written (or no change), 1 refused/aborted, 2 usage, editor rc otherwise.
"""

import hashlib
import os
import shlex
import subprocess
import sys
import tempfile
from argparse import ArgumentParser

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sort_vault_keys import line_bag, sort_text, split_blocks  # noqa: E402
from vault import decrypt_data, encrypt_data, load_vault, read_decrypted  # noqa: E402

VAULT_MARKER = b"$ANSIBLE_VAULT"


def fingerprint(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def editor_command(explicit):
    for candidate in (explicit, os.environ.get("EDITOR"), os.environ.get("VISUAL")):
        if candidate:
            return shlex.split(candidate)
    return ["vi"]


def refuse(message, keep=None):
    print(f"refusing to write the vault: {message}", file=sys.stderr)
    if keep:
        print(f"the edited text is kept at {keep}", file=sys.stderr)
    return 1


def write_atomically(path, data, mode):
    directory = os.path.dirname(os.path.abspath(path))
    handle, temporary = tempfile.mkstemp(dir=directory, prefix=".vault-", suffix=".tmp")
    try:
        with os.fdopen(handle, "wb") as out:
            out.write(data)
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def main(argv=None):
    parser = ArgumentParser(description=__doc__, add_help=True)
    parser.add_argument("vault", help="encrypted vault file to edit")
    parser.add_argument("--editor", help="editor command (default: $EDITOR, $VISUAL, vi)")
    args = parser.parse_args(argv)

    path = os.path.abspath(args.vault)
    if not os.path.isfile(path):
        print(f"no such vault file: {path}", file=sys.stderr)
        return 2
    with open(path, "rb") as handle:
        head = handle.read(4096)
    if VAULT_MARKER not in head:
        return refuse(f"{path} is not an encrypted vault; encrypt it first")
    before = fingerprint(path)

    try:
        vault = load_vault()
        original = read_decrypted(path, vault)
    except SystemExit:
        raise
    except Exception as error:  # noqa: BLE001 - report a clean decryption failure
        print(f"could not decrypt {path}: {error}", file=sys.stderr)
        return 1

    handle, plain = tempfile.mkstemp(prefix="vault-edit-", suffix=".yml")
    with os.fdopen(handle, "wb") as out:
        out.write(original)

    rc = subprocess.run(editor_command(args.editor) + [plain]).returncode
    if rc != 0:
        refuse(f"the editor exited with status {rc}", keep=plain)
        return rc

    with open(plain, encoding="utf-8") as handle:
        text = handle.read()
    if text == original.decode("utf-8"):
        os.unlink(plain)
        print("No changes; the vault is untouched.")
        return 0
    if fingerprint(path) != before:
        return refuse(
            "it changed while you were editing, so saving would drop the secrets "
            "written in the meantime; merge them into the edited text and re-run",
            keep=plain,
        )

    content = text if text.endswith("\n") else text + "\n"
    _, blocks = split_blocks(content)
    if not blocks:
        return refuse("the edited text has no top-level keys", keep=plain)
    ordered = sort_text(content)
    if ordered is None or line_bag(content) != line_bag(ordered):
        return refuse("the edited text does not normalise", keep=plain)

    try:
        data = ordered.encode("utf-8")
        ciphertext = encrypt_data(data, vault)
        if decrypt_data(ciphertext, vault) != data:
            return refuse(
                "the encrypted result did not decrypt back to the edited text",
                keep=plain,
            )
        write_atomically(path, ciphertext, os.stat(path).st_mode & 0o777)
    except Exception as error:  # noqa: BLE001 - report a clean encryption failure
        return refuse(f"encryption failed ({error})", keep=plain)
    os.unlink(plain)
    return 0


if __name__ == "__main__":
    sys.exit(main())
