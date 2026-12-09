name := 'cosmic-ext-applet-eyedropper'
appid := 'io.github.nalladev.CosmicExtAppletEyedropper'
manifest := appid + '.json'


rootdir := ''
prefix := '/usr'

# Installation paths
base-dir := absolute_path(clean(rootdir / prefix))
cargo-target-dir := env('CARGO_TARGET_DIR', 'target')
appdata-dst := base-dir / 'share' / 'appdata' / appid + '.metainfo.xml'
bin-dst := base-dir / 'bin' / name
desktop-dst := base-dir / 'share' / 'applications' / appid + '.desktop'
icon-dst := base-dir / 'share' / 'icons' / 'hicolor' / 'scalable' / 'apps' / appid + '-symbolic.svg'
icon-color-dst := base-dir / 'share' / 'icons' / 'hicolor' / 'scalable' / 'apps' / appid + '.svg'


# Default recipe which runs `just build-release`
default: build-release

# Runs `cargo clean`
clean:
    cargo clean

# Removes vendored dependencies
clean-vendor:
    rm -rf .cargo vendor vendor.tar

# Clean everything build-related: cargo artifacts, vendored deps, flatpak build
# dirs + cache, python bytecode. Downside: next build and flatpak-install start
# cold (recompile / re-download). Don't run while a flatpak build is in progress
# (it removes the temp manifest and build dir being used).
clean-dist: clean clean-vendor
    rm -rf build-dir .flatpak-builder flatpak-repo flatpak/local-build.json
    rm -rf scripts/__pycache__

# Compiles with debug profile
build-debug *args:
    cargo build {{args}}

# Compiles with release profile
build-release *args: (build-debug '--release' args)

# Compiles release profile with vendored dependencies
build-vendored *args: vendor-extract (build-release '--frozen --offline' args)

# Formats the codebase
fmt *args:
    cargo fmt {{args}}

# Runs a cargo type check
check *args:
    cargo check {{args}}

# Runs clippy lints (same flags as CI)
lint *args:
    cargo clippy --all --all-targets --all-features {{args}} -- -D warnings -W clippy::pedantic

# Runs clippy lints with JSON message format
lint-json: (lint '--message-format=json')

# Run the application for testing purposes
run *args:
    env RUST_BACKTRACE=full cargo run --release {{args}}

# Runs the application in development mode
run-dev *args:
    env RUST_BACKTRACE=full cargo run {{args}}

# Installs files
install:
    install -Dm0755 {{ cargo-target-dir / 'release' / name }} {{bin-dst}}
    install -Dm0644 resources/app.desktop {{desktop-dst}}
    install -Dm0644 resources/app.metainfo.xml {{appdata-dst}}
    install -Dm0644 resources/icon.svg {{icon-dst}}
    install -Dm0644 resources/icon-color.svg {{icon-color-dst}}

# Uninstalls installed files
uninstall:
    rm -f {{bin-dst}} {{desktop-dst}} {{icon-dst}} {{icon-color-dst}}

# Compiles and packages a .deb with the release profile
build-deb: build-release
    command -v cargo-deb || cargo install cargo-deb
    cargo deb

# Installs the locally-built .deb
install-deb:
    apt install --reinstall ./target/debian/*.deb

# Compiles and packages an .rpm with the release profile
build-rpm: build-release
    command -v cargo-generate-rpm || cargo install cargo-generate-rpm
    strip -s {{ cargo-target-dir / 'release' / name }}
    cargo generate-rpm

# Installs the locally-built .rpm
install-rpm:
    dnf install ./target/generate-rpm/*.rpm

# Vendor dependencies locally into vendor.tar
vendor:
    mkdir -p .cargo
    cargo vendor --sync Cargo.toml | head -n -1 > .cargo/config.toml
    echo 'directory = "vendor"' >> .cargo/config.toml
    echo >> .cargo/config.toml
    tar pcf vendor.tar .cargo vendor
    rm -rf .cargo vendor

# Extracts vendored dependencies
vendor-extract:
    rm -rf vendor
    tar pxf vendor.tar

# Regenerate flatpak cargo sources only if Cargo.lock changed.
# The generator is cloned into ${TMPDIR:-/tmp} once; /tmp self-cleans on reboot.
vendor-flatpak:
    #!/usr/bin/env bash
    set -euo pipefail
    OUT="cargo-sources.json"
    if [ ! -f "$OUT" ] || [ Cargo.lock -nt "$OUT" ]; then
        echo "Regenerating $OUT ..."
        CACHE="${TMPDIR:-/tmp}/flatpak-builder-tools"
        if [ ! -d "$CACHE/.git" ]; then
            git clone --quiet --depth 1 https://github.com/flatpak/flatpak-builder-tools.git "$CACHE"
        fi
        python3 "$CACHE/cargo/flatpak-cargo-generator.py" -o "$OUT" Cargo.lock
    else
        echo "$OUT is up to date"
    fi

# Build and install the local test build from the root manifest and working tree.
flatpak-install *args: vendor-flatpak
    #!/usr/bin/env bash
    set -euo pipefail
    flatpak-builder --user --install --ccache --keep-build-dirs --disable-tests  --force-clean {{args}} build-dir {{manifest}}
    echo "Installed local test build — add the applet to the panel to test"
    echo "Replaces if any existing applet (store version or local build)"

# Remove the local test build.
flatpak-uninstall:
    flatpak uninstall --user {{appid}}
    echo "To get the production copy back, reinstall from the COSMIC store."

# Cut a release. The first run adds an empty <release> to resources/app.metainfo.xml
# and stops; write its <description>, then run the same command again to bump
# Cargo.toml, run the CI checks, commit "release: X.Y.Z", tag vX.Y.Z and push both.
# If anything fails nothing is reverted: fix it and re-run the same command.
# Usage: just release 0.7.0   (a leading 'v' is accepted)
release version:
    python3 scripts/release.py "{{version}}"

# Update libcosmic to the latest master commit, regenerate the Flatpak cargo
# sources, and type-check. Run after a COSMIC release to pick up new libcosmic
# APIs/fixes. Review the diff before committing: git diff Cargo.lock flatpak/cargo-sources.json
# If libcosmic introduced breaking changes, fix them before committing.
deps-update:
    cargo update -p libcosmic
    just vendor-flatpak
    cargo check