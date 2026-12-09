"""Coverage for ``scripts/edit_vault.py``.

The helper decrypts and re-encrypts through the Ansible vault API, so the tests
run it under the ansible-core interpreter and drive it with a fake editor; the
vault is created with ``scripts/vault.py``.
"""
from __future__ import annotations

import os
import stat

PASSWORD = "test-vault-password\n"
VAULT_TEXT = '---\nvault_zeta: "z"\nvault_alpha: "a"\n'

EDIT_WITH_TEXT = """#!/bin/sh
printf '%s' "$FAKE_EDIT_TEXT" > "$1"
"""

EDIT_AND_TOUCH_VAULT = """#!/bin/sh
printf '%s' "$FAKE_EDIT_TEXT" > "$1"
printf 'vault_written_by_a_deploy: "x"\\n' >> "$FAKE_VAULT_PATH"
"""

EDIT_FAILS = """#!/bin/sh
printf '%s' "$FAKE_EDIT_TEXT" > "$1"
exit 3
"""


def make_executable(path):
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def setup(tmp_path, write_file, editor_body):
    env = {"ANSIBLE_VAULT_PASSWORD_FILE": str(write_file("vault-password", PASSWORD))}
    editor = make_executable(write_file("fake-editor", editor_body))
    return env, editor


def encrypted_vault(write_file, run_ansible_python, env, text=VAULT_TEXT, mode=0o600):
    path = write_file("vault.yml", text, mode=mode)
    result = run_ansible_python("vault.py", "encrypt", path, env=env)
    assert result.returncode == 0, result.stderr
    return path


def decrypted(run_ansible_python, env, path):
    result = run_ansible_python("vault.py", "view", path, env=env)
    assert result.returncode == 0, result.stderr
    return result.stdout


def test_saves_sorted_vault_and_keeps_mode(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = encrypted_vault(write_file, run_ansible_python, env)
    path.chmod(0o640)
    edited = VAULT_TEXT + 'vault_middle: "m"\n'

    result = run_ansible_python(
        "edit_vault.py",
        path,
        "--editor",
        editor,
        env={**env, "FAKE_EDIT_TEXT": edited},
    )

    assert result.returncode == 0, result.stderr
    assert path.read_bytes().startswith(b"$ANSIBLE_VAULT")
    assert decrypted(run_ansible_python, env, path) == (
        '---\nvault_alpha: "a"\nvault_middle: "m"\nvault_zeta: "z"\n'
    )
    assert stat.S_IMODE(path.stat().st_mode) == 0o640
    assert not list(tmp_path.glob("vault-edit-*")), "the plaintext copy must be removed"


def test_unchanged_edit_leaves_the_vault_untouched(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = encrypted_vault(write_file, run_ansible_python, env)
    before = path.read_bytes()

    result = run_ansible_python(
        "edit_vault.py",
        path,
        "--editor",
        editor,
        env={**env, "FAKE_EDIT_TEXT": VAULT_TEXT},
    )

    assert result.returncode == 0, result.stderr
    assert "No changes" in result.stdout
    assert path.read_bytes() == before
    assert not list(tmp_path.glob("vault-edit-*"))


def test_refuses_a_save_when_the_vault_changed_while_editing(
    tmp_path, write_file, run_ansible_python
):
    env, editor = setup(tmp_path, write_file, EDIT_AND_TOUCH_VAULT)
    path = encrypted_vault(write_file, run_ansible_python, env)
    edited = VAULT_TEXT + 'vault_new: "n"\n'

    result = run_ansible_python(
        "edit_vault.py",
        path,
        "--editor",
        editor,
        env={**env, "FAKE_EDIT_TEXT": edited, "FAKE_VAULT_PATH": str(path)},
    )

    assert result.returncode == 1
    assert "changed while you were editing" in result.stderr
    # The externally written vault is untouched, and the edit is kept for merging.
    assert path.read_text().endswith('vault_written_by_a_deploy: "x"\n')
    kept = [line.rsplit(" ", 1)[-1] for line in result.stderr.splitlines() if "kept at" in line]
    assert kept, result.stderr
    assert "vault_new" in open(kept[0], encoding="utf-8").read()


def test_editor_failure_aborts_without_writing(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_FAILS)
    path = encrypted_vault(write_file, run_ansible_python, env)
    before = path.read_bytes()

    result = run_ansible_python(
        "edit_vault.py",
        path,
        "--editor",
        editor,
        env={**env, "FAKE_EDIT_TEXT": VAULT_TEXT + 'vault_new: "n"\n'},
    )

    assert result.returncode == 3
    assert "the editor exited with status 3" in result.stderr
    assert path.read_bytes() == before


def test_editor_from_environment(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = encrypted_vault(write_file, run_ansible_python, env)

    result = run_ansible_python(
        "edit_vault.py",
        path,
        env={**env, "EDITOR": str(editor), "FAKE_EDIT_TEXT": VAULT_TEXT + 'vault_new: "n"\n'},
    )

    assert result.returncode == 0, result.stderr
    assert "vault_new" in decrypted(run_ansible_python, env, path)


def test_refuses_an_empty_edit(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = encrypted_vault(write_file, run_ansible_python, env)
    before = path.read_bytes()

    result = run_ansible_python(
        "edit_vault.py",
        path,
        "--editor",
        editor,
        env={**env, "FAKE_EDIT_TEXT": ""},
    )

    assert result.returncode == 1
    assert "no top-level keys" in result.stderr
    assert path.read_bytes() == before


def test_wrong_password_aborts_without_writing(tmp_path, write_file, run_ansible_python):
    env, editor = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = encrypted_vault(write_file, run_ansible_python, env)
    before = path.read_bytes()
    wrong = {
        "ANSIBLE_VAULT_PASSWORD_FILE": str(write_file("wrong-password", "another-password\n")),
        "FAKE_EDIT_TEXT": VAULT_TEXT + 'vault_new: "n"\n',
    }

    result = run_ansible_python("edit_vault.py", path, "--editor", editor, env=wrong)

    assert result.returncode == 1
    assert "could not decrypt" in result.stderr
    assert path.read_bytes() == before


def test_refuses_a_plaintext_file(tmp_path, write_file, run_ansible_python):
    env, _ = setup(tmp_path, write_file, EDIT_WITH_TEXT)
    path = write_file("vault.yml", VAULT_TEXT, mode=0o600)

    result = run_ansible_python("edit_vault.py", path, env=env)

    assert result.returncode == 1
    assert "not an encrypted vault" in result.stderr
    assert path.read_text() == VAULT_TEXT


def test_missing_vault_is_a_usage_error(tmp_path, run_ansible_python):
    result = run_ansible_python("edit_vault.py", tmp_path / "absent.yml")

    assert result.returncode == 2
    assert "no such vault file" in result.stderr
