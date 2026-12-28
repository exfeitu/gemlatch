use super::AppResult;
use std::{
    env, fs, io,
    path::{Path, PathBuf},
};

fn refused() -> io::Error {
    io::Error::other(
        "Extract GemLatch into a dedicated writable folder, or explicitly select a workspace with --root.",
    )
}

fn same(a: &Path, b: &Path) -> bool {
    #[cfg(windows)]
    {
        a.as_os_str().eq_ignore_ascii_case(b.as_os_str())
    }
    #[cfg(not(windows))]
    {
        a == b
    }
}

pub(super) fn validate_directory(dir: &Path) -> AppResult<()> {
    let path = fs::canonicalize(dir)?;
    if path.parent().is_none() || !path.is_dir() {
        return Err(refused().into());
    }
    for name in ["USERPROFILE", "HOME", "LOCALAPPDATA", "APPDATA"] {
        if let Some(base) = env::var_os(name).and_then(|x| fs::canonicalize(x).ok())
            && (base.ancestors().any(|x| same(x, &path))
                || ["Desktop", "Downloads", "Documents", "Pictures", "Videos"]
                    .iter()
                    .any(|x| same(&base.join(x), &path)))
        {
            return Err(refused().into());
        }
    }
    let blocked = [
        "WINDIR",
        "SystemRoot",
        "ProgramFiles",
        "ProgramFiles(x86)",
        "ProgramData",
        "TEMP",
        "TMP",
    ]
    .iter()
    .filter_map(env::var_os)
    .map(PathBuf::from)
    .chain([env::temp_dir()]);
    for base in blocked.filter_map(|dir| fs::canonicalize(dir).ok()) {
        if path.ancestors().any(|x| same(x, &base)) {
            return Err(refused().into());
        }
    }
    if path.components().any(|part| {
        let v = part.as_os_str().to_string_lossy().to_ascii_lowercase();
        v.starts_with("_mei")
            || v.starts_with("rar$")
            || v.ends_with(".zip")
            || matches!(
                v.as_str(),
                ".gemlatch-update" | ".ssh" | ".gnupg" | ".aws" | ".codex" | ".git" | ".kube"
            )
    }) {
        return Err(refused().into());
    }
    tempfile::Builder::new()
        .prefix(".gemlatch-check-")
        .tempfile_in(&path)
        .map_err(|_| refused())?;
    Ok(())
}

pub(super) fn workspace(explicit: Option<PathBuf>, dir: &Path) -> AppResult<PathBuf> {
    let path = if let Some(p) = explicit {
        p
    } else if let Some(p) = env::var_os("GEMINI_MCP_WORKSPACE").filter(|v| !v.is_empty()) {
        let selected = PathBuf::from(p);
        if !selected.is_absolute() {
            return Err(refused().into());
        }
        selected
    } else {
        let config = dir.join("scripts/tray/config.json");
        let last = dir.join(".runtime/last-workspace.txt");
        let selected = if config.try_exists()? {
            let text = fs::read_to_string(config)?;
            let json: serde_json::Value =
                serde_json::from_str(text.trim_start_matches('\u{feff}'))?;
            json.as_object()
                .ok_or_else(refused)?
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case("Workspace"))
                .map(|(_, value)| value)
                .map(|v| v.as_str().map(PathBuf::from).ok_or_else(refused))
                .transpose()?
        } else {
            None
        };
        let selected = if selected.is_none() && last.try_exists()? {
            Some(PathBuf::from(
                fs::read_to_string(last)?
                    .trim_start_matches('\u{feff}')
                    .trim(),
            ))
        } else {
            selected
        };
        let selected = selected.unwrap_or_else(|| dir.to_owned());
        if !selected.is_absolute() {
            return Err(refused().into());
        }
        selected
    };
    if !path.is_dir() {
        return Err(io::Error::other("--root must be a non-empty existing directory").into());
    }
    if same(&fs::canonicalize(&path)?, dir) {
        validate_directory(dir)?;
    }
    Ok(path)
}

pub(super) fn controls(dir: &Path) -> Vec<PathBuf> {
    [
        "gemlatch.exe",
        "gemlatch",
        "ngrok.exe",
        "cloudflared.exe",
        "ngrok-local.yml",
        "scripts",
        "backups",
        "worktrees",
        ".ssh",
        ".gnupg",
        ".aws",
        ".codex",
        ".kube",
        "packages",
        "start.bat",
        "start-delegate.bat",
        "allowlist.toml",
        "secret.key",
        "lead.key",
        ".runtime",
        ".gemlatch-update",
    ]
    .into_iter()
    .map(|name| dir.join(name))
    .collect()
}
