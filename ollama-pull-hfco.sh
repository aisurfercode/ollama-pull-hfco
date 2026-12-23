#!/usr/bin/env bash
umask 022

# --- Parse args ---
USE_CURL=0
ARGS=()
for arg in "$@"; do
  if [[ "$arg" == "--use-curl" ]]; then
    USE_CURL=1
  else
    ARGS+=("$arg")
  fi
done

REF="${ARGS[0]:?Usage: sudo ollama-pull-hfco.sh [--use-curl] hf.co/<user>/<repo>[:<tag>]}"

# --- Parse ref ---
U="${REF#hf.co/}"
U="${U#huggingface.co/}"
if [[ "$U" == *:* ]]; then
  TAG="${U##*:}"; REPO="${U%:*}"
else
  TAG="Q4_K_M"; REPO="$U"
fi
TAG_UPPER="${TAG^^}"

# --- Token (read from original user's home) ---
ORIG_HOME=$(getent passwd "${SUDO_USER:-$USER}" | cut -d: -f6)
HF_TOKEN=""
if [[ -n "${HF_TOKEN:-}" ]]; then
  :
elif [[ -f "$ORIG_HOME/.config/huggingface/token" ]]; then
  HF_TOKEN=$(cat "$ORIG_HOME/.config/huggingface/token")
elif [[ -f "$ORIG_HOME/.cache/huggingface/token" ]]; then
  HF_TOKEN=$(cat "$ORIG_HOME/.cache/huggingface/token")
fi
echo "  token: ${HF_TOKEN:0:10}..."

# --- Models dir (from running process) ---
MODELS_DIR="${OLLAMA_MODELS:-}"
if [[ -z "$MODELS_DIR" ]]; then
  PID=$(systemctl show ollama -p MainPID --value 2>/dev/null || true)
  if [[ -n "$PID" && "$PID" != "0" && -r "/proc/$PID/environ" ]]; then
    MODELS_DIR=$(tr '\0' '\n' < "/proc/$PID/environ" | grep '^OLLAMA_MODELS=' | cut -d= -f2-)
  fi
fi
if [[ -z "$MODELS_DIR" ]]; then
  SVC_USER=$(systemctl show ollama -p User --value 2>/dev/null || true)
  if [[ -n "$SVC_USER" ]]; then
    SVC_HOME=$(getent passwd "$SVC_USER" | cut -d: -f6)
    MODELS_DIR="$SVC_HOME/.ollama/models"
  else
    MODELS_DIR="$ORIG_HOME/.ollama/models"
  fi
fi

BLOBS_DIR="$MODELS_DIR/blobs"
MANIFEST_DIR="$MODELS_DIR/manifests/hf.co/$REPO"
mkdir -p "$BLOBS_DIR" "$MANIFEST_DIR"

# --- Auth header ---
AUTH=()
[[ -n "$HF_TOKEN" ]] && AUTH=(-H "Authorization: Bearer $HF_TOKEN")

# --- Manifest ---
echo "→ $REPO:$TAG_UPPER"
MANIFEST_JSON=$(curl -sfL \
  -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
  "${AUTH[@]}" \
  "https://huggingface.co/v2/$REPO/manifests/$TAG_UPPER") || {
  echo "✗ manifest fetch failed" >&2; exit 1
}

CONFIG_DIGEST=$(echo "$MANIFEST_JSON" | jq -r '.config.digest')
LAYER_COUNT=$(echo "$MANIFEST_JSON" | jq '.layers | length')

# --- Layers ---
for i in $(seq 0 $((LAYER_COUNT - 1))); do
  DIGEST=$(echo "$MANIFEST_JSON" | jq -r ".layers[$i].digest")
  MEDIA_TYPE=$(echo "$MANIFEST_JSON" | jq -r ".layers[$i].mediaType")
  SIZE=$(echo "$MANIFEST_JSON" | jq -r ".layers[$i].size")
  BLOB_PATH="$BLOBS_DIR/${DIGEST/:/-}"
  BLOB_URL="https://huggingface.co/v2/$REPO/blobs/$DIGEST"

  # Resume-aware skip
  if [[ -f "$BLOB_PATH" ]]; then
    ACTUAL_SIZE=$(stat -c%s "$BLOB_PATH")
    if [[ "$ACTUAL_SIZE" == "$SIZE" ]]; then
      echo "  ✓ exists"; continue
    else
      echo "  ↻ resuming ($ACTUAL_SIZE/$SIZE)..."
    fi
  fi

  if [[ "$MEDIA_TYPE" == "application/vnd.ollama.image.model" ]]; then

    if [[ $USE_CURL -eq 1 ]]; then
      echo "  ↓ model ($SIZE B) via curl (single stream, resume)..."
      attempt=1
      while [[ $attempt -le 20 ]]; do
        echo "  attempt $attempt..."
        curl -fL -C - "${AUTH[@]}" "$BLOB_URL" -o "$BLOB_PATH" && break
        echo "  ✗ attempt $attempt failed, retrying in 10s..."
        sleep 10
        attempt=$((attempt + 1))
      done
      [[ -f "$BLOB_PATH" && -s "$BLOB_PATH" ]] || {
        echo "✗ download failed after 20 attempts" >&2; exit 1
      }
    else
      echo "  ↓ model ($SIZE B) via aria2c (8 parallel, unlimited retry)..."
      aria2c -x 8 -s 8 -c \
        --max-tries=0 \
        --retry-wait=10 \
        --timeout=60 \
        --header="Authorization: Bearer $HF_TOKEN" \
        -d "$BLOBS_DIR" \
        -o "$(basename "$BLOB_PATH")" \
        "$BLOB_URL" || {
        echo "✗ aria2c download failed" >&2; exit 1
      }
      rm -f "$BLOB_PATH.aria2"
    fi

    ACTUAL_SIZE=$(stat -c%s "$BLOB_PATH")
    if [[ "$ACTUAL_SIZE" != "$SIZE" ]]; then
      echo "  ⚠ size mismatch: expected $SIZE, got $ACTUAL_SIZE"
    fi

    # --- SHA-256 digest verification ---
    EXPECTED="${DIGEST#sha256:}"
    ACTUAL_HASH=$(sha256sum "$BLOB_PATH" | awk '{print $1}')
    if [[ "$ACTUAL_HASH" != "$EXPECTED" ]]; then
      echo "✗ digest mismatch — deleting corrupted blob" >&2
      rm -f "$BLOB_PATH"
      exit 1
    fi

    echo "  ✓ digest verified"

  else
    echo "  ↓ $MEDIA_TYPE ($SIZE B)"
    curl -sfL "${AUTH[@]}" "$BLOB_URL" -o "$BLOB_PATH" || {
      echo "✗ blob fetch failed" >&2; exit 1
    }
  fi
done

# --- Config blob ---
CONFIG_BLOB="$BLOBS_DIR/${CONFIG_DIGEST/:/-}"
if [[ ! -f "$CONFIG_BLOB" ]]; then
  echo "  ↓ config"
  curl -sfL "${AUTH[@]}" "https://huggingface.co/v2/$REPO/blobs/$CONFIG_DIGEST" -o "$CONFIG_BLOB" || {
    echo "✗ config fetch failed" >&2; exit 1
  }
fi

# --- Write manifest ---
echo "$MANIFEST_JSON" | jq . > "$MANIFEST_DIR/$TAG_UPPER"

echo ""
echo "✓ done → ollama run hf.co/$REPO:$TAG_UPPER"   
