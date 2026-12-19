#!/bin/bash

# Builds a Lambda's deployment package from scratch: Linux wheels for every
# pinned dependency in the function's requirements.lock, plus all of its .py
# files. No Docker or EC2 needed - pip downloads wheels built for the Lambda
# runtime instead of building for this machine.
#
# Usage: ./package_for_lambda.sh <function_dir>
#   e.g. ./package_for_lambda.sh invocation
# Writes <function_dir>/deployed_assets.zip (override with OUTPUT_ZIP=path),
# plus deployed_assets.build.json recording the input hash it was built from.
#
#        ./package_for_lambda.sh --hash <function_dir>
# Prints the function's input hash without building. lib/versions.ts uses this
# for the version check at synth, so there is only one hash implementation.

# Exit immediately if a command exits with a non-zero status
set -euo pipefail

# Hash of everything that goes into a function's package: its .py files and
# requirements.lock. Each file contributes "<name>\0<sha256 of contents>\n",
# in sorted order, and the result is hashed again.
input_hash() {
    (
        cd "$1"
        printf '%s\n' ./*.py requirements.lock | sed 's|^\./||' | LC_ALL=C sort | while read -r file; do
            printf '%s\0%s\n' "$file" "$(shasum -a 256 "$file" | cut -d' ' -f1)"
        done
    ) | shasum -a 256 | cut -d' ' -f1
}

if [ "${1:-}" = "--hash" ] && [ $# -eq 2 ]; then
    cd "$(dirname "$0")"
    input_hash "${2%/}"
    exit 0
fi

if [ $# -ne 1 ]; then
    echo "Usage: $0 <function_dir>" >&2
    echo "       $0 --hash <function_dir>" >&2
    exit 1
fi

# Resolve the output path before changing directories, so a relative
# OUTPUT_ZIP is relative to where the script was run from
if [ -n "${OUTPUT_ZIP:-}" ]; then
    ZIP_PATH="$(cd "$(dirname "$OUTPUT_ZIP")" && pwd)/$(basename "$OUTPUT_ZIP")"
fi

cd "$(dirname "$0")"
SCRIPT_DIR="$(pwd)"
FUNCTION_DIR="${1%/}"

if [ ! -f "$FUNCTION_DIR/requirements.lock" ]; then
    echo "No requirements.lock found in $FUNCTION_DIR" >&2
    exit 1
fi

ZIP_PATH="${ZIP_PATH:-$SCRIPT_DIR/$FUNCTION_DIR/deployed_assets.zip}"
BUILD_INFO_PATH="${ZIP_PATH%.zip}.build.json"

# Hash the inputs before building, so the recorded hash describes exactly
# what went into this zip even if files change mid-build
INPUT_HASH="$(input_hash "$FUNCTION_DIR")"

# Must match the Lambda's runtime and architecture in lib/app.ts. The Python 3.12
# runtime runs on Amazon Linux 2023 (glibc 2.34), which can run any wheel built
# for glibc 2.34 or older. pip only accepts the exact tags it is given and
# prefers them in the order listed, so list every glibc version, newest first.
# manylinux2014 is the legacy name for 2.17, which some wheels still use alone.
PYTHON_VERSION="3.12"
GLIBC_MINOR_MAX=34
PLATFORMS=()
for minor in $(seq "$GLIBC_MINOR_MAX" -1 17); do
    PLATFORMS+=("manylinux_2_${minor}_x86_64")
done
PLATFORMS+=("manylinux2014_x86_64")

BUILD_DIR="$FUNCTION_DIR/build"

# Pinned pip in its own venv (shared by all functions), so the build doesn't
# depend on whichever pip the machine happens to have (older versions mishandle
# --python-version)
PIP_VERSION="25.3"
BUILD_VENV=".build_venv"

echo "=== Starting Lambda deployment packaging for $FUNCTION_DIR ==="

# Step 0: Set up the build tooling (re-created only when the pip pin changes)
if [ "$("$BUILD_VENV/bin/pip" --version 2>/dev/null | awk '{print $2}')" != "$PIP_VERSION" ]; then
    echo "Setting up build venv with pip $PIP_VERSION..."
    rm -rf "$BUILD_VENV"
    python3 -m venv "$BUILD_VENV"
    "$BUILD_VENV/bin/python" -m pip install --quiet --disable-pip-version-check "pip==$PIP_VERSION"
fi

# Step 1: Start from an empty build directory so nothing stale carries over
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# Step 2: Install the exact pinned dependencies as Linux wheels.
# requirements.lock lists the full dependency tree, so --no-deps skips
# resolution and installs precisely what is pinned.
echo "Installing dependencies from requirements.lock..."
PLATFORM_ARGS=()
for platform in "${PLATFORMS[@]}"; do
    PLATFORM_ARGS+=(--platform "$platform")
done
"$BUILD_VENV/bin/python" -m pip install \
    --requirement "$FUNCTION_DIR/requirements.lock" \
    --target "$BUILD_DIR" \
    --python-version "$PYTHON_VERSION" \
    --implementation cp \
    "${PLATFORM_ARGS[@]}" \
    --only-binary=:all: \
    --no-deps \
    --no-compile \
    --disable-pip-version-check \
    --quiet

# Console scripts are never used by the Lambda. Drop their RECORD entries too:
# pip embeds the build venv's absolute path in each script, so their hashes
# would otherwise make the zip depend on where it was built.
rm -rf "$BUILD_DIR/bin"
find "$BUILD_DIR" -path "*.dist-info/RECORD" -exec sed -i '' '/^\.\.\/\.\.\/bin\//d' {} +

# Step 3: Copy all of the Python source files
echo "Copying source files..."
cp "$FUNCTION_DIR"/*.py "$BUILD_DIR/"

# Step 4: Zip deterministically (sorted entries, fixed timestamps, no extra
# attributes) so identical inputs always produce an identical zip
echo "Creating zip archive $ZIP_PATH..."
rm -f "$ZIP_PATH"
(
    cd "$BUILD_DIR"
    find . -name "__pycache__" -prune -o -type f ! -name ".DS_Store" -print | sort > ../.zip_manifest
    tr '\n' '\0' < ../.zip_manifest | xargs -0 touch -t 198001010000
    zip -X -q -9 "$ZIP_PATH" -@ < ../.zip_manifest
)
rm -f "$FUNCTION_DIR/.zip_manifest"

# Step 5: Record which inputs this zip was built from. lib/versions.ts compares
# this with the current input hash at synth to catch stale zips.
printf '{\n  "input_hash": "%s"\n}\n' "$INPUT_HASH" > "$BUILD_INFO_PATH"

echo "=== Deployment package $ZIP_PATH created successfully ==="
