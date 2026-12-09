"""Coverage for ``scripts/vault.py``.

The helper imports ansible, so the tests run it under the ansible-core
interpreter that ``scripts/ansible-python.sh`` resolves; the fixture skips when
the toolchain is not installed.
"""
from __future__ import annotations

import stat

PASSWORD = "test-vault-password\n"
PLAINTEXT = '---\nvault_alpha: "a"\nvault_zeta: "z"\n'


def password_env(tmp_path, write_file, value=PASSWORD, name="vault-password"):
    return {"ANSIBLE_VAULT_PASSWORD_FILE": str(write_file(name, value))}


def test_encrypt_then_view_round_trips(tmp_path, write_file, run_ansible_python):
    env = password_env(tmp_path, write_file)
    path = write_file("vault.yml", PLAINTEXT, mode=0o644)

    result = run_ansible_python("vault.py", "encrypt", path, env=env)
    assert result.returncode == 0, result.stderr
    assert path.read_bytes().startswith(b"$ANSIBLE_VAULT")
    assert stat.S_IMODE(path.stat().st_mode) == 0o600

    result = run_ansible_python("vault.py", "view", path, env=env)
    assert result.returncode == 0, result.stderr
    assert result.stdout == PLAINTEXT


def test_view_rejects_a_wrong_password(tmp_path, write_file, run_ansible_python):
    path = write_file("vault.yml", PLAINTEXT, mode=0o600)
    encrypt = run_ansible_python("vault.py", "encrypt", path, env=password_env(tmp_path, write_file))
    assert encrypt.returncode == 0, encrypt.stderr

    wrong = password_env(tmp_path, write_file, "another-password\n", "wrong-password")
    result = run_ansible_python("vault.py", "view", path, env=wrong)

    assert result.returncode == 1
    assert "could not decrypt" in result.stderr


def test_missing_password_file_is_reported(tmp_path, write_file, run_ansible_python):
    path = write_file("vault.yml", PLAINTEXT)

    result = run_ansible_python(
        "vault.py",
        "view",
        path,
        env={"ANSIBLE_VAULT_PASSWORD_FILE": str(tmp_path / "absent")},
    )

    assert result.returncode == 1
    assert "vault password file not found" in result.stderr


def test_unset_password_file_is_reported(tmp_path, write_file, run_ansible_python):
    path = write_file("vault.yml", PLAINTEXT)

    result = run_ansible_python(
        "vault.py", "view", path, env={"ANSIBLE_VAULT_PASSWORD_FILE": ""}
    )

    assert result.returncode == 1
    assert "ANSIBLE_VAULT_PASSWORD_FILE is not set" in result.stderr


def test_view_rejects_a_plaintext_file(tmp_path, write_file, run_ansible_python):
    env = password_env(tmp_path, write_file)
    path = write_file("vault.yml", PLAINTEXT)

    result = run_ansible_python("vault.py", "view", path, env=env)

    assert result.returncode == 1
    assert "could not decrypt" in result.stderr


def test_usage_without_arguments(run_ansible_python):
    result = run_ansible_python("vault.py")

    assert result.returncode == 2
    assert "usage:" in result.stderr
