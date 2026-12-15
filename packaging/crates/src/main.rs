//! `cargo install publr`: the publr command, installed by https://publr.dev/install.sh the
//! first time (macOS, Linux), then run with the same arguments. The command itself is not
//! Rust; this crate only finds or installs it. The same script is in packaging/npm and
//! packaging/pypi.

#[cfg(unix)]
const SCRIPT: &str = r#"bin="${PUBLR_BIN_DIR:-$HOME/.local/bin}/publr"
if [ ! -x "$bin" ]; then
    echo "publr: installing the publr command from https://publr.dev/install.sh" >&2
    curl -fsSL https://publr.dev/install.sh | sh >&2
fi
[ -x "$bin" ] || { echo "publr: the install did not finish; see https://publr.app/agents" >&2; exit 1; }
exec "$bin" "$@""#;

#[cfg(unix)]
fn main() {
    use std::os::unix::process::CommandExt;
    let err = std::process::Command::new("sh")
        .arg("-c")
        .arg(SCRIPT)
        .arg("publr")
        .args(std::env::args_os().skip(1))
        .exec();
    eprintln!("publr: {err}");
    std::process::exit(1);
}

#[cfg(not(unix))]
fn main() {
    eprintln!("publr: the publr command runs on macOS and Linux; see https://publr.app/agents");
    std::process::exit(1);
}
