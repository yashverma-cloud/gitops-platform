#!/usr/bin/env bash
# Downloads the pinned CLI tools into ./bin and checks every download against its sha256 in versions.env.
# yamllint and checkov go into a local virtualenv (.venv). Nothing is installed outside this folder; no sudo.
# Usage: scripts/tools.sh [tool...]   (no arguments: all of them; see the list at the bottom)
source "$(dirname "$0")/lib.sh"

[[ "$(uname -s)/$(uname -m)" == "Linux/x86_64" ]] || die "the pinned checksums are for Linux x86_64 (WSL2 included)"
mkdir -p bin

# get_tool <name> <version> <url> <sha256> [file inside the .tar.gz or .zip]
get_tool() {
  local name=$1 version=$2 url=$3 sum=$4 member=${5:-} tmp
  [[ -x "bin/$name" && -f "bin/.$name-$version" ]] && return 0
  tmp=$(mktemp -d)
  curl -fsSL --retry 3 -o "$tmp/download" "$url"
  echo "$sum  $tmp/download" | sha256sum --check --quiet - || die "sha256 mismatch for $url"
  if [[ -z "$member" ]]; then
    mv "$tmp/download" "bin/$name"
  elif [[ "$url" == *.zip ]]; then
    python3 -m zipfile -e "$tmp/download" "$tmp/unzipped"  # python3 instead of unzip, which is often missing
    mv "$tmp/unzipped/$member" "bin/$name"
  else
    tar -xzf "$tmp/download" -C "$tmp" "$member"
    mv "$tmp/$member" "bin/$name"
  fi
  chmod +x "bin/$name"
  rm -rf "$tmp" "bin/.$name-"*
  touch "bin/.$name-$version"
  echo "installed $name $version"
}

# get_pip_tool <name> <version>: installs a Python CLI into .venv and links it into ./bin
get_pip_tool() {
  local name=$1 version=$2
  [[ -x "bin/$name" && -f "bin/.$name-$version" ]] && return 0
  [[ -x .venv/bin/python ]] || python3 -m venv .venv
  .venv/bin/pip install --quiet --disable-pip-version-check "$name==$version"
  ln -sf "../.venv/bin/$name" "bin/$name"
  rm -f "bin/.$name-"*
  touch "bin/.$name-$version"
  echo "installed $name $version"
}

gh_release=https://github.com
tools=("$@")
(( ${#tools[@]} )) || tools=(kind kubectl kustomize kubeconform yamllint kyverno conftest checkov terraform tflint gitleaks)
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
    yamllint) get_pip_tool yamllint "$YAMLLINT_VERSION" ;;
    kyverno) get_tool kyverno "$KYVERNO_VERSION" \
      "$gh_release/kyverno/kyverno/releases/download/$KYVERNO_VERSION/kyverno-cli_${KYVERNO_VERSION}_linux_x86_64.tar.gz" \
      "$KYVERNO_SHA256" kyverno ;;
    conftest) get_tool conftest "$CONFTEST_VERSION" \
      "$gh_release/open-policy-agent/conftest/releases/download/$CONFTEST_VERSION/conftest_${CONFTEST_VERSION#v}_Linux_x86_64.tar.gz" \
      "$CONFTEST_SHA256" conftest ;;
    checkov) get_pip_tool checkov "$CHECKOV_VERSION" ;;
    terraform) get_tool terraform "$TERRAFORM_VERSION" \
      "https://releases.hashicorp.com/terraform/$TERRAFORM_VERSION/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" \
      "$TERRAFORM_SHA256" terraform ;;
    tflint) get_tool tflint "$TFLINT_VERSION" \
      "$gh_release/terraform-linters/tflint/releases/download/$TFLINT_VERSION/tflint_linux_amd64.zip" \
      "$TFLINT_SHA256" tflint ;;
    gitleaks) get_tool gitleaks "$GITLEAKS_VERSION" \
      "$gh_release/gitleaks/gitleaks/releases/download/$GITLEAKS_VERSION/gitleaks_${GITLEAKS_VERSION#v}_linux_x64.tar.gz" \
      "$GITLEAKS_SHA256" gitleaks ;;
    *) die "unknown tool: $tool" ;;
  esac
done
