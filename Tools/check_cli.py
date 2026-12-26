"""Use only disposable files to review reporting and baseline behavior."""
import json
from pathlib import Path
import subprocess
import tempfile


def run(*args, success=True):
    result = subprocess.run([".build/debug/contour-tool", *args], capture_output=True, text=True, timeout=30)
    if (result.returncode == 0) != success:
        raise AssertionError((result.returncode, result.stderr))
    if success:
        return json.loads(result.stdout)


with tempfile.TemporaryDirectory() as folder:
    base = Path(folder)
    root = base / "tree"
    root.mkdir()
    (root / "a").write_bytes(b"hello")
    (root / "b").symlink_to(root / "a")
    before, after = base / "first.json", base / "second.json"
    assert run("summary", root, "1")["skippedLinks"] == 1
    assert run("snapshot", root, before)["total"]["logicalBytes"] == 5
    run("snapshot", root, before, success=False)
    run("snapshot", root, root / "nested.json", success=False)
    assert not (root / "nested.json").exists()
    (root / "a").write_bytes(b"hello again")
    (root / "c").write_bytes(b"!")
    assert run("snapshot", root, after)["total"]["files"] == 2
    result = run("diff", before, after)
    assert result["added"] == ["c"] and result["changed"] == ["a"]
    assert result["directories"] == [{"directory": "(root)", "before": 5, "after": 12}]
    after.write_bytes(b"{")
    run("diff", before, after, success=False)
    print("Contour CLI: PASS")
