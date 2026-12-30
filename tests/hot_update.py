"""Exercise an isolated Windows relay with an actual, newer test executable."""
import argparse
import hashlib
import http.client
import http.server
import json
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import threading
import time

REPO = Path(__file__).resolve().parents[1]


def wait(check, seconds=20):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        try:
            if check():
                return
        except OSError:
            pass
        time.sleep(0.12)
    raise RuntimeError("deadline expired")


def version(path):
    return subprocess.check_output([str(path), "--version"], text=True).split()[1]


def exercise(root, exe, newer):
    runtime = root / ".runtime"
    relay = runtime / "relay"
    relay.mkdir(parents=True)
    work = root / "workspace"
    work.mkdir()
    host = relay / "gemlatch.exe"
    binary = root / "gemlatch.exe"
    shutil.copy2(exe, host)
    shutil.copy2(exe, binary)
    key = runtime / "secret.key"
    policy = root / "allowlist.toml"
    shutil.copy2(REPO / "allowlist.toml", policy)
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    args = ["--root", str(work), "--port", str(port), "--host", "127.0.0.1",
            "--allowlist", str(policy), "--key-file", str(key)]
    proc = subprocess.Popen([host, *args, "--hot-host"], cwd=root,
                            stdout=subprocess.DEVNULL, stderr=open(root / "server.log", "wb"))

    def connection():
        return http.client.HTTPConnection("127.0.0.1", port, timeout=18)

    def health():
        with_conn = connection()
        try:
            with_conn.request("GET", "/health")
            return json.loads(with_conn.getresponse().read())
        finally:
            with_conn.close()

    try:
        wait(lambda: proc.poll() is not None or health()["status"] == "ok")
        assert proc.poll() is None, "relay failed to start"
        current = version(binary)
        assert health()["version"] == current
        print("relay health OK", current, flush=True)
        saved = key.read_bytes()
        conn = connection()
        conn.request("GET", "/health", headers={"X-Forwarded-For": "192.0.2.1"})
        assert conn.getresponse().status == 403
        conn.close()
        auth = {"Authorization": "Bearer " + saved.decode().strip(),
                "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                "X-Forwarded-For": "192.0.2.1", "Host": "example.invalid"}
        body = json.dumps({"jsonrpc": "2.0", "id": 32, "method": "tools/list", "params": {}})

        def tools(conn):
            conn.request("POST", "/mcp", body, headers=auth)
            resp = conn.getresponse()
            assert resp.status == 200, resp.status
            assert json.loads(resp.read())["result"]["tools"]

        conn = connection()
        tools(conn)
        conn.close()
        print("MCP and forwarding boundary OK", flush=True)
        # Real updater transaction. Only the transport/download is replaced by
        # local fixture bytes; all package and binary version checks still run.
        config = root / "scripts/tray/config.json"
        config.parent.mkdir(parents=True)
        config.write_text('{"HomeComputer":{"SshAlias":"fixture"}}', encoding="utf-8")
        cache = runtime / "updates"
        cache.mkdir()
        tag = "v" + version(newer)
        assert tuple(map(int, tag[1:].split("."))) > tuple(map(int, current.split(".")))
        package = f"gemlatch-{tag}-windows-x86_64.zip"
        site = "/exfeitu/gemlatch/releases/"

        class Releases(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                data = b""
                if self.path == "/repos" + site + "latest":
                    self.send_response(self.server.limit)
                    self.send_header("X-RateLimit-Remaining", "0")
                elif self.path == site + "latest":
                    self.send_response(302)
                    self.send_header("Location", "https://github.com" + site + "tag/" + tag)
                else:
                    payload = (root / package).read_bytes()
                    hashes = (hashlib.sha256(payload).hexdigest() + "  " + package + "\n").encode()
                    assets = {package: payload, "SHA256SUMS.txt": hashes}
                    link = site + "download/" + tag + "/"
                    if self.path == site + "expanded_assets/" + tag:
                        data = "".join(
                            f'<li><a href="{link}{name}"></a><span>sha256:{hashlib.sha256(content).hexdigest()}</span></li>'
                            for name, content in assets.items()).encode()
                    elif self.path.startswith(link) and self.path[len(link):] in assets:
                        data = assets[self.path[len(link):]]
                    else:
                        self.send_error(404)
                        return
                    self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Releases)
        ps = root / "apply.ps1"
        ps.write_text(r"""
param($PidToCheck,$Tag,$Source,$NewImage,$Mode,$Port)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.IO.Compression
$code=[IO.File]::ReadAllText("$Source\scripts\ReleaseUpdate.cs")
if(!$code.Contains('WebRequest.Create(uri)')){throw 'Test transport missing'}
$code=$code.Replace('WebRequest.Create(uri)',('WebRequest.Create("http://127.0.0.1:'+$Port+'"+uri.AbsolutePath)')).Replace('request.Proxy = proxy;', 'request.Proxy = null;')
Add-Type -TypeDefinition $code -ReferencedAssemblies System.Core,System.IO.Compression,System.Web.Extensions
$engine=[GemLatch.ReleaseUpdate]
$files=$engine.GetField('Files',[Reflection.BindingFlags]'NonPublic,Static').GetValue($null)
$root=$PSScriptRoot
$cache="$root\.runtime\updates"
$buf=[IO.MemoryStream]::new()
$zip=[IO.Compression.ZipArchive]::new($buf,'Create',$true)
foreach ($name in $files) {
    $item=$zip.CreateEntry("gemlatch-$Tag-windows-x86_64/$name")
    $stream=$item.Open()
    $src=if ($name -eq 'gemlatch.exe') {$NewImage}
    elseif($name -like '*.bat'){"$Source\scripts\$name"}else{"$Source\$name"}
    $data=[IO.File]::ReadAllBytes($src)
    $stream.Write($data,0,$data.Length)
    $stream.Dispose()
}
$zip.Dispose()
[IO.File]::WriteAllBytes("$root\gemlatch-$Tag-windows-x86_64.zip",$buf.ToArray())
$process=Get-Process -Id $PidToCheck
@{Gateway=@{Id=$process.Id;Executable=$process.Path;StartTimeUtcTicks=$process.StartTime.ToUniversalTime().Ticks}} |
    ConvertTo-Json | Set-Content -Encoding UTF8 "$root\.runtime\processes.json"
$state=@{}
$script=[IO.File]::ReadAllText("$Source\scripts\update.ps1").Replace('Local\GemLatchGateway',"Local\Fixture$PidToCheck")
try{
    $result=& ([scriptblock]::Create($script)) -Action HotInstall -InstallRoot $root -ExpectedTag $Tag -ProgressState $state
    if(!$result.Installed -or $result.Tag -ne $Tag){throw 'missing upgrade'}
    if($Mode -ne 'pass'){throw 'unexpected activation'}
} catch {
    $expected=if($Mode -eq 'busy'){'busy'}else{'rollback'}
    if($Mode -eq 'pass' -or $state.Failure -ne $expected){
        Write-Output $_.Exception.GetBaseException().StackTrace
        throw
    }
}
if(!$state.WebFallback){throw 'Missing GitHub rate limit fallback'}
""", encoding="utf-8-sig")
        # Stub announces an upgrade but exits instead of serving MCP.
        broken = root / "broken.exe"
        subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                        "Add-Type -OutputType ConsoleApplication -OutputAssembly .\\broken.exe "
                        "-TypeDefinition 'class Broken { static void Main(string[] args) {"
                        'if(args.Length==1 && args[0]=="--version") System.Console.WriteLine("gemlatch '
                        + tag[1:] + '"); else { System.Console.Write("GLPIPE01"); '
                        'System.Console.Out.Flush(); System.Console.OpenStandardInput().ReadByte(); } } }\''
                        ], cwd=root, check=True)
        failures = []
        timings = []
        stopped = threading.Event()

        def loop():
            client = connection()
            try:
                tools(client)
                original = client.sock
                while not stopped.is_set():
                    start = time.monotonic()
                    tools(client)
                    assert client.sock is original, "HTTP keep-alive lost"
                    timings.append(time.monotonic()-start)
                    stopped.wait(.04)
            except BaseException as exc:
                failures.append(type(exc).__name__)
            finally:
                client.close()

        threads = [threading.Thread(target=loop) for _ in range(2)]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for t in threads:
            t.start()
        try:
            for image, mode in [(newer, "busy"), (broken, "fail"), (newer, "pass")]:
                server.limit = 403 if mode == "fail" else 429
                before = len(timings)
                waiting = connection()
                waiting.putrequest("POST", "/mcp", skip_host=True)
                for header, value in auth.items():
                    waiting.putheader(header, value)
                waiting.putheader("Content-Length", str(len(body)))
                waiting.endheaders(body[:-1].encode())
                txn = subprocess.Popen(["powershell.exe", "-NoProfile", "-NonInteractive",
                                        "-ExecutionPolicy", "Bypass", "-File", ps, str(proc.pid),
                                        tag, REPO, image, mode, str(server.server_port)])
                try:
                    wait(lambda: (cache / "pending/switch").is_file() or txn.poll() is not None, 55)
                    if mode == "busy":
                        began = time.monotonic()
                        assert txn.wait(timeout=45) == 0, "long request not protected"
                        print("busy wait", round(time.monotonic()-began, 2), flush=True)
                    else:
                        time.sleep(1)
                        assert txn.poll() is None, "did not wait for the in-flight request"
                    waiting.send(body[-1:].encode())
                    response = waiting.getresponse()
                    assert response.status == 200 and json.loads(response.read())["result"]["tools"]
                finally:
                    waiting.close()
                    code = txn.wait(timeout=45)
                assert code == 0, code
                expected = tag[1:] if mode == "pass" else current
                wait(lambda: health()["version"] == expected)
                assert version(binary) == expected
                assert binary.read_bytes() == (newer if mode == "pass" else exe).read_bytes()
                assert key.read_bytes() == saved and "fixture" in config.read_text()
                assert not (cache / "pending").exists()
                assert not failures and len(timings) > before
                print("API", server.limit, mode, expected, "connections intact", len(timings)-before, flush=True)
        finally:
            server.shutdown()
            server.server_close()
            stopped.set()
            for t in threads:
                t.join()
        assert not failures, failures
        print("continuous MCP requests", len(timings), "errors", len(failures),
              "max ms", round(1000*max(timings)), flush=True)

    finally:
        proc.terminate()
        proc.wait(timeout=8)
        time.sleep(0.6)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--next", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="gemlatch-hot-") as tmp:
        exercise(Path(tmp), args.exe.resolve(), args.next.resolve())
