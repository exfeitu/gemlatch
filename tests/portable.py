"""Portable installation and recovery tests, only on isolated disposable copies."""
import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from http_smoke import _free_port, _rpc_port, _stop_server

REPO = Path(__file__).resolve().parents[1]
ENV = {k: v for k, v in os.environ.items() if k.upper() not in
       ("GEMINI_MCP_WORKSPACE", "GEMLATCH_NGROK_DOMAIN")}
PS = ["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"]


def health(port):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
    try:
        connection.request("GET", "/health")
        response = connection.getresponse()
        return response.status == 200 and json.loads(response.read())["status"] == "ok"
    except OSError:
        return False
    finally:
        connection.close()


def verify(app, cwd, marker, *args, hot=False):
    port = _free_port()
    exe = app / "gemlatch.exe"
    secret = "secret.key"
    if hot:
        relay = app / ".runtime" / "relay"
        relay.mkdir()
        exe = Path(shutil.copyfile(exe, relay / exe.name))
        secret = ".runtime/secret.key"
        args = ("--hot-host", "--root", str(app), "--allowlist", str(app / "allowlist.toml"),
                "--key-file", str(app / secret))
    proc = subprocess.Popen([exe, "--port", str(port), *args], cwd=cwd, env=ENV,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(60):
            assert proc.poll() is None, "portable gateway exited early"
            if health(port):
                break
            time.sleep(.1)
        else:
            raise AssertionError("not healthy")
        key = (app / secret).read_text().strip()

        def call(name, **params):
            data = _rpc_port(port, key, "tools/call", {"name": name, "arguments": params})
            return json.dumps(data)

        assert marker in call("batch_read", items=[{"path": "marker.txt"}])
        if marker == "installed-content":
            for rel in [secret, "scripts/test.txt", "ngrok-local.yml", ".runtime/private.txt", "allowlist.toml"]:
                old = (app / rel).read_text().strip()
                private = key if rel == secret else "protected-fixture"
                assert private not in call("batch_read", items=[{"path": rel}])
                call("safe_patch", edits=[{"path": rel, "old_str": private, "new_str": "modified"}])
                assert (app / rel).read_text().strip() == old
            assert "protected-fixture" not in call("code_search", query="protected-fixture", path=".")
    finally:
        _stop_server(proc)


def check(exe, base):
    app = base / "portable app"
    scripts = app / "scripts"
    runtime = app / ".runtime"
    cwd = base / "shortcut"
    selected = base / "configured"
    for path in [scripts / "tray", runtime, cwd, selected]:
        path.mkdir(parents=True)
    shutil.copyfile(exe, app / "gemlatch.exe")
    for name in ["start.ps1", "portable.ps1"]:
        shutil.copyfile(REPO / "scripts" / name, scripts / name)
    (app / "allowlist.toml").write_text("# protected-fixture\n" + (REPO / "allowlist.toml").read_text())
    for path in [scripts / "test.txt", runtime / "private.txt", app / "ngrok-local.yml"]:
        path.write_text("protected-fixture")
    for directory, marker in [(app, "installed-content"), (cwd, "shortcut-content"), (selected, "chosen-content")]:
        (directory / "marker.txt").write_text(marker)
    verify(app, cwd, "installed-content")
    verify(app, cwd, "installed-content", hot=True)
    last = runtime / "last-workspace.txt"
    last.write_text(str(selected))
    verify(app, cwd, "chosen-content")
    cfg = scripts / "tray" / "config.json"
    cfg.write_text(json.dumps({"Workspace": str(cwd)}))
    verify(app, selected, "shortcut-content")
    verify(app, cwd, "chosen-content", "--root", str(selected))
    cfg.write_text(json.dumps({"Workspace": str(base / "missing")}))
    def reject(env):
        r = subprocess.run([app / "gemlatch.exe", "--port", str(_free_port())],
                           cwd=cwd, env=env, timeout=8, capture_output=True)
        assert r.returncode != 0
    reject(ENV)
    cfg.unlink()
    last.unlink()
    reject(dict(ENV, TEMP=str(base), TMP=str(base)))
    # Deny file creation only on this disposable installation. Keep the ACL
    # non-inheritable and remove it before testing the two double-click paths.
    def set_write_denial(operation):
        command = (
            "$ErrorActionPreference='Stop';$path=$env:FIXTURE_DIR;$acl=[IO.Directory]::GetAccessControl($path);"
            "$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User;"
            "$rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,'CreateFiles','Deny');"
            f"$acl.{operation}AccessRule{'' if operation == 'Add' else 'Specific'}($rule);"
            "[IO.Directory]::SetAccessControl($path,$acl)"
        )
        subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", command],
                       env=dict(ENV, FIXTURE_DIR=str(app)), check=True, timeout=15)

    set_write_denial("Add")
    try:
        reject(ENV)
    finally:
        set_write_denial("Remove")
    # Test both batch entry points without launching a real provider.
    stub = scripts / "start.ps1"
    stub.write_text('param([string]$Workspace,[switch]$EnableDelegate)\n'
                    '. "$PSScriptRoot\\portable.ps1"\n'
                    '$r=Resolve-GatewayWorkspace (Split-Path -Parent $PSScriptRoot) $Workspace\n'
                    '[IO.File]::WriteAllText("$PSScriptRoot\\result","$r|$EnableDelegate")')
    for name in ["start.bat", "start-delegate.bat"]:
        shutil.copyfile(REPO / "scripts" / name, app / name)
        subprocess.run(["cmd.exe", "/d", "/c", str(app / name)], cwd=cwd, env=ENV,
                       input=b"\r\n\r\n", capture_output=True, timeout=12, check=True)
        assert (scripts / "result").read_text() == f"{app}|{'delegate' in name}"
    print("Portable defaults, protected files, both launchers and saved selections passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--exe", required=True, type=Path)
    args = parser.parse_args()
    (REPO / ".runtime").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=REPO / ".runtime", prefix="portable-") as folder:
        check(args.exe.resolve(), Path(folder))
