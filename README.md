# ollama-pull-hfco
[![CI](https://github.com/aisurfercode/ollama-pull-hfco/actions/workflows/ci.yml/badge.svg)](https://github.com/aisurfercode/ollama-pull-hfco/actions/workflows/ci.yml)   

Pull `hf.co` models into Ollama with your Hugging Face token, parallel downloads, and infinite resume.

```
sudo ./ollama-pull-hfco.sh hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF:Q4_K_M
ollama run hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF:Q4_K_M
```

That's it. The model appears in `ollama list` as a first-class `hf.co/...` entry.

## What it does

1. Reads your HF token from `~/.config/huggingface/token` (via `$SUDO_USER` when run with `sudo`)
2. Detects Ollama's models directory from the running service's process environment
3. Fetches the OCI manifest from Hugging Face's registry API
4. Downloads all blobs (GGUF model, config, template) with:
   - **8 parallel connections** via `aria2c` (default), or single-stream `curl` with `--use-curl`
   - **Infinite retries** with 10s backoff
   - **Byte-level resume** — kill it, SSH drops, power cuts — re-run and it continues
5. Writes blobs and manifest into Ollama's local registry layout

Ollama sees a fully-pulled model. No Modelfile, no `ollama create`, no file moving.

## Why it exists

`ollama pull hf.co/...` fails in three common scenarios:

- Ollama runs as a system service (`ollama` user) and has no access to your HF token
- Unauthenticated blob downloads hit HF's rate limit → `maximum retries exceeded`
- No resume — a dropped connection on a 3 GB file means starting over

This script solves all three by speaking Ollama's wire protocol from outside, with your credentials and a resilient download engine.

## Usage

```
# Default: aria2c, 8 parallel connections, unlimited retries
sudo ./ollama-pull-hfco.sh hf.co/user/repo:Q4_K_M

# Constrained system: single curl stream, resume-capable
sudo ./ollama-pull-hfco.sh --use-curl hf.co/user/repo:Q5_K_M

# Then:
ollama run hf.co/user/repo:Q4_K_M
```

## Requirements

| Dependency | Purpose |
|-----------|---------|
| `bash` ≥ 4 | Script runtime |
| `curl` | Manifest + small blob fetches |
| `jq` | JSON parsing |
| `aria2c` | Parallel download (default) |
| `systemctl` | Service PID detection (Linux) |

```
sudo apt install aria2 jq   # Debian/Ubuntu
sudo dnf install aria2 jq   # Fedora
```

## How it works

```
  sudo ./ollama-pull-hfco.sh hf.co/user/repo:Q4_K_M
  │
  ├─ 1. Read token from $SUDO_USER's home
  ├─ 2. Read OLLAMA_MODELS from /proc/<pid>/environ
  ├─ 3. GET huggingface.co/v2/user/repo/manifests/Q4_K_M
  ├─ 4. For each layer:
  │     ├─ model (GGUF) → aria2c -x 8 -c --max-tries=0
  │     └─ config/template → curl (small, single request)
  └─ 5. Write manifest → $MODELS/manifests/hf.co/user/repo/Q4_K_M
  │
  Result: ollama run hf.co/user/repo:Q4_K_M ✓ 
```

## FAQ

**Why not just use `hf download`?**

`hf download` is a good tool for getting files *from* Hugging Face. It's not a tool for getting files *into Ollama*. Specifically:

| Concern | `hf download` | `ollama-pull-hfco` |
|---------|--------------|-------------------|
| Knows Ollama's blob layout (sha256-named files in `$MODELS/blobs/`) | No — downloads to its own cache or `--local-dir` | Yes — writes directly to the correct blob path |
| Fetches the OCI manifest from HF's registry API | No — it's a file downloader, not a registry client | Yes — that's step 1 |
| Writes the manifest into `$MODELS/manifests/hf.co/...` | No | Yes — that's what makes `ollama list` see it |
| Resume after a hard drop (connection dies mid-stream) | No — `hf_xet` (the Rust transfer layer) retries individual chunks but cannot resume the entire transfer from a byte offset | Yes — `aria2c -c` or `curl -C -` resume from the exact byte |
| Infinite retry | No — fixed retry budget in `hf_xet` | Yes — `--max-tries=0` (aria2c) or unbounded shell loop (curl) |
| Works under `sudo` with your token | No — looks at root's HF config | Yes — reads token from `$SUDO_USER`'s home explicitly |
| Dependency weight | Python + `huggingface_hub` + `hf_xet` (Rust) | `curl` + `jq` + `aria2c` (C) |

You *can* use `hf download` as a manual workaround (download the GGUF, write a Modelfile, `ollama create`). But then the model appears as a local name, not as `hf.co/user/repo:tag`, and you've done 5 steps by hand instead of 1.

**Why not just fix Ollama?**

Ollama's pull path is a single Go binary with a fixed HTTP client, no external auth injection point, and a hardcoded retry budget. A PR would need to touch their registry client, retry logic, and download scheduler. This script speaks the same wire protocol from outside — no upstream dependency.

**Why `aria2c` and not `wget` or plain `curl`?**

`aria2c` is the only common CLI that does all three: parallel connections, per-chunk resume (survives process death), and unlimited retries — in a single binary with no scripting. `wget` has no parallel download. Plain `curl` needs a shell loop for retry and can only resume the whole file, not individual chunks.

**Why does it need `sudo`?**

It doesn't always. The script detects the models directory dynamically from the running Ollama service's process environment (`/proc/<pid>/environ`). If you run `ollama serve` as your own user, you already have write access to that directory — just run the script without `sudo`.

`sudo` is the extreme use-case: Consider when Ollama is running as a separate system service (user `ollama`), so the blob store lives in a directory you don't own. The script needs root to write there. It still uses *your* token (read from `$SUDO_USER`'s home), not root's.   

## License

MIT

   
