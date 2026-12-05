#!/usr/bin/env bash
# Downloads the pinned CLI tools into ./bin and checks every download against its sha256 in versions.env.
# yamllint goes into a local virtualenv (.venv). Nothing is installed outside this folder; no sudo.
# Usage: scripts/tools.sh [kind] [kubectl] [kustomize] [kubeconform] [yamllint]   (no arguments: all of them)
source "$(dirname "$0")/lib.sh"

[[ "$(uname -s)/$(uname -m)" == "Linux/x86_64" ]] || die "the pinned checksums are for Linux x86_64 (WSL2 included)"
mkdir -p bin

# get_tool <name> <version> <url> <sha256> [file inside the .tar.gz]
get_tool() {
  local name=$1 version=$2 url=$3 sum=$4 member=${5:-} tmp
  [[ -x "bin/$name" && -f "bin/.$name-$version" ]] && return 0
  tmp=$(mktemp -d)
  curl -fsSL --retry 3 -o "$tmp/download" "$url"
  echo "$sum  $tmp/download" | sha256sum --check --quiet - || die "sha256 mismatch for $url"
  if [[ -n "$member" ]]; then
    tar -xzf "$tmp/download" -C "$tmp" "$member"
    mv "$tmp/$member" "bin/$name"
  else
    mv "$tmp/download" "bin/$name"
  fi
  chmod +x "bin/$name"
  rm -rf "$tmp" "bin/.$name-"*
  touch "bin/.$name-$version"
  echo "installed $name $version"
}

get_yamllint() {
  [[ -x bin/yamllint && -f "bin/.yamllint-$YAMLLINT_VERSION" ]] && return 0
  python3 -m venv .venv
  .venv/bin/pip install --quiet --disable-pip-version-check "yamllint==$YAMLLINT_VERSION"
  ln -sf ../.venv/bin/yamllint bin/yamllint
  rm -f bin/.yamllint-*
  touch "bin/.yamllint-$YAMLLINT_VERSION"
  echo "installed yamllint $YAMLLINT_VERSION"
}

gh_release=https://github.com
tools=("$@")
(( ${#tools[@]} )) || tools=(kind kubectl kustomize kubeconform yamllint)
for tool in "${tools[@]}"; do
  case $tool in
    kind) get_tool kind "$KIND_VERSION" \
      "$gh_release/kubernetes-sigs/kind/releases/download/$KIND_VERSION/kind-linux-amd64" "$KIND_SHA256" ;;
    kubectl) get_tool kubectl "$KUBECTL_VERSION" \
      "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/amd64/kubectl" "$KUBECTL_SHA256" ;;
    kustomize) get_tool kustomize "$KUSTOMIZE_VERSION" \
      "$gh_release/kubernetes-sigs/kustomize/releases/download/kustomize%2F$KUSTOMIZE_VERSION/kustomize_${KUSTOMIZE_VERSION}_linux_amd64.tar.gz" \
      "$KUSTOMIZE_SHA256" kustomize ;;
    kubeconform) get_tool kubeconform "$KUBECONFORM_VERSION" \
      "$gh_release/yannh/kubeconform/releases/download/$KUBECONFORM_VERSION/kubeconform-linux-amd64.tar.gz" \
      "$KUBECONFORM_SHA256" kubeconform ;;
    yamllint) get_yamllint ;;
    *) die "unknown tool: $tool" ;;
  esac
done
