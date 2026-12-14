#!/bin/bash
# Installs the speech models (about 2.7 GB) and checks them against known hashes.
# Usage: setup-models.sh [nano|full ...]     LOCAL_MODELS=dir reuses dir/nano and dir/full instead of downloading.
set -euo pipefail
dest="$HOME/Library/Application Support/Interject/Models"
get() {   # name repo revision weights-hash index-hash
  local d="$dest/$1"; mkdir -p "$d"
  for f in index.json vocab.json alignment.json weights.bin; do
    [ -f "$d/$f" ] && continue
    if [ -f "${LOCAL_MODELS:-/nonexistent}/$1/$f" ]; then cp -c "$LOCAL_MODELS/$1/$f" "$d/$f.part"
    else curl -fL --progress-bar -o "$d/$f.part" "https://huggingface.co/$2/resolve/$3/$f"; fi
    mv "$d/$f.part" "$d/$f"
  done
  (cd "$d" && shasum -a 256 -c - <<< "$4  weights.bin
$5  index.json
71fdbd5e26b07d5310d59ab46e3dda6e2bc9f143e9ed21a4c47b14ab1604517e  vocab.json
8d9588869cf05c4244e33fd797fafb38677d30ff9fc18f27f50a805d228551f3  alignment.json") || { echo "$1 does not match; delete $d and run this again." >&2; exit 1; }
}
for m in "${@:-nano full}"; do for n in $m; do case $n in
  nano) get nano Muesli-HQ/cohere-transcribe-2.0-nano-metal-q8q4 042544cad3afbb6f2a87b1b892d0ca0bb5d420c8 c32f944353bd0b442c26bc0d7d7488d3707e336854e6038283236fb64047bd91 de8e0889760a76b8f28f29ce78341ef1bde7f123b2ca338f1ef4935d7de87bb3 ;;
  full) get full Muesli-HQ/cohere-transcribe-2.0-metal-q8q4 28653b354d35fb964ddb6d894d9990d6422f0dc0 86679bb806e381f26bdfd236b4a13e85e1845bccf8cea9a63557d2a0a9503a36 2d61820cee343bec6c8cc7f587ccc87dd4fb8d1ba2fa9dd4dc4095bdf3ce2838 ;;
  *) echo "unknown model $n" >&2; exit 1 ;;
esac; done; done
