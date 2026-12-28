"""Build the release without embedding local checkout or registry paths."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def roots():
    home = Path.home()
    return [(home, "/home/build"), (ROOT, "/src/gemlatch"),
            (Path(os.getenv("CARGO_HOME", home / ".cargo")).resolve(), "/cargo"),
            (Path(os.getenv("RUSTUP_HOME", home / ".rustup")).resolve(), "/rustup")]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target")
    target = parser.parse_args().target
    env = os.environ.copy()
    flags = env.get("CARGO_ENCODED_RUSTFLAGS") or "\x1f".join(shlex.split(env.get("RUSTFLAGS", "")))
    # rustc prefers the last match. Map Cargo cache paths after parent directories.
    options = [flags] if flags else []
    for path, replacement in roots():
        for prefix in sorted({str(path), path.as_posix()}):
            options.append(f"--remap-path-prefix={prefix}={replacement}")
    env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(options)
    command = ["cargo", "build", "--release", "--locked"]
    if target:
        command.extend(["--target", target])
    subprocess.run(command, cwd=ROOT, env=env, check=True)


if __name__ == "__main__":
    main()
