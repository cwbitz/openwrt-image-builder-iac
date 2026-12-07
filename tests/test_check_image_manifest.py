"""Coverage for ``scripts/check_image_manifest.py``."""
from __future__ import annotations


MANIFEST = """\
base-files - 1-r1
kmod-sched-cake - 6.12.1-r1
luci - 25.12.1-r1
"""


def test_all_required_packages_present(run_python, write_file):
    manifest = write_file("image.manifest", MANIFEST)

    result = run_python(
        "check_image_manifest.py",
        "--manifest",
        manifest,
        "--requirements",
        "base-files,kmod-sched-cake,luci",
    )

    assert result.returncode == 0, result.stdout + result.stderr
    assert "OK" in result.stdout


def test_missing_package_is_reported(run_python, write_file):
    manifest = write_file("image.manifest", MANIFEST)

    result = run_python(
        "check_image_manifest.py",
        "--manifest",
        manifest,
        "--requirements",
        "kmod-sched-cake,kmod-veth",
    )

    assert result.returncode == 1
    assert "kmod-veth" in result.stderr
    assert "kmod-sched-cake" not in result.stderr


def test_empty_requirement_list_passes(run_python, write_file):
    manifest = write_file("image.manifest", MANIFEST)

    result = run_python("check_image_manifest.py", "--manifest", manifest)

    assert result.returncode == 0, result.stdout + result.stderr


def test_missing_manifest_fails(run_python, tmp_path):
    result = run_python(
        "check_image_manifest.py",
        "--manifest",
        tmp_path / "absent.manifest",
        "--requirements",
        "base-files",
    )

    assert result.returncode == 1
    assert "cannot read the image manifest" in result.stderr
