#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# versions-a-construire.sh — releases FreeBSD dont l'image mfsBSD SE reste à
# construire, pour le flux GitHub Actions du dépôt papilip/mfsbsd-se.
#
#   sh versions-a-construire.sh          # détection (lancement quotidien)
#   sh versions-a-construire.sh 15.1     # cette version seulement
#
# Sortie : une ligne JSON, la matrice du flux ([] si tout est déjà publié) :
#
#   [{"version":"15.2","vm":"15.2","latest":true}]
#
#   version : release à construire ;
#   vm      : release de la machine virtuelle de construction : la même si
#             l'action vmactions/freebsd-vm épinglée la propose, sinon la
#             plus récente de la même majeure ;
#   latest  : vrai pour la plus récente des versions maintenues.
#
# Détection : table « Supported FreeBSD releases » de la page sécurité du
# projet. Une release y entre à son annonce officielle, pas au dépôt de ses
# archives sur le miroir, quelques jours plus tôt (elles peuvent encore être
# remplacées). Sont retenues celles à partir de MIN_VERSION, sans release
# `mfsbsd-se-<version>` dans ce dépôt.
#
# Toute réponse inattendue est une erreur, jamais une liste vide : un flux
# vert veut dire « rien à construire », pas « rien trouvé ».
#
# Variables : GITHUB_REPOSITORY (défaut papilip/mfsbsd-se), GH_TOKEN
# (facultatif : limite de l'API GitHub plus haute), MIN_VERSION (défaut 15.1,
# première image de ce dépôt).
set -eu

die() {
  echo "versions-a-construire : $*" >&2
  exit 1
}

REPO="${GITHUB_REPOSITORY:-papilip/mfsbsd-se}"
MIN_VERSION="${MIN_VERSION:-15.1}"
SECURITY_URL=https://www.freebsd.org/security/
WORKFLOW="$(dirname "$0")/.github/workflows/build.yml"

# curl borné dans le temps : une requête suspendue est abandonnée, puis
# retentée.
fetch_url() {
  curl --connect-timeout 10 --max-time 30 --retry 3 --retry-max-time 120 "$@"
}

# Code HTTP d'une adresse, corps ignoré (000 si le réseau échoue).
http_code() {
  fetch_url -sSL -o /dev/null -w '%{http_code}' "$1" || true
}

api_code() {
  if [ -n "${GH_TOKEN:-}" ]; then
    fetch_url -sSL -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $GH_TOKEN" "$1" || true
  else
    http_code "$1"
  fi
}

# Versions X.Y, une par ligne, triées de la plus ancienne à la plus récente.
sort_versions() {
  sort -t. -k1,1n -k2,2n -u
}

# Vrai si $1 >= $2.
at_least() {
  [ "$(printf '%s\n%s\n' "$1" "$2" | sort_versions | tail -n 1)" = "$1" ]
}

# Vrai si la release existe, faux si elle manque ; erreur sinon.
published() {
  code=$(api_code "https://api.github.com/repos/$REPO/releases/tags/mfsbsd-se-$1")
  case "$code" in
    200) return 0 ;;
    404) return 1 ;;
    *) die "release mfsbsd-se-$1 : réponse $code de l'API GitHub" ;;
  esac
}

# Release de la machine virtuelle pour construire $1 (voir l'en-tête).
vm_release() {
  major="${1%%.*}"
  minor="${1##*.}"
  while [ "$minor" -ge 0 ]; do
    code=$(http_code "https://raw.githubusercontent.com/vmactions/freebsd-vm/$VM_REF/conf/$major.$minor.conf")
    case "$code" in
      200)
        echo "$major.$minor"
        return 0
        ;;
      404) minor=$((minor - 1)) ;;
      *) die "vmactions/freebsd-vm $major.$minor : réponse $code" ;;
    esac
  done
  die "aucune machine virtuelle FreeBSD $major dans l'action épinglée : relevez vmactions/freebsd-vm dans build.yml"
}

[ $# -le 1 ] || die "usage : sh versions-a-construire.sh [X.Y]"

# Commit de l'action, lu dans le flux : écrit à un seul endroit.
VM_REF=$(sed -n 's|.*uses: vmactions/freebsd-vm@\([0-9a-f]\{40\}\).*|\1|p' "$WORKFLOW")
[ -n "$VM_REF" ] || die "commit de vmactions/freebsd-vm introuvable dans $WORKFLOW"

html=$(fetch_url -fsSL "$SECURITY_URL") || die "page illisible : $SECURITY_URL"
supported=$(printf '%s\n' "$html" |
  sed -n '/id="sup"/,/<\/table>/p' |
  grep -Eo 'releng/[0-9]+\.[0-9]+' | cut -d/ -f2 | sort_versions) || true
[ -n "$supported" ] || die "aucune release dans la table de $SECURITY_URL (page modifiée ?)"
newest=$(printf '%s\n' "$supported" | tail -n 1)
echo "maintenues : $(printf '%s' "$supported" | tr '\n' ' ')" >&2

todo=""
if [ -n "${1:-}" ]; then
  printf '%s' "$1" | grep -Eq '^[0-9]+\.[0-9]+$' || die "version X.Y attendue : $1"
  if published "$1"; then
    die "la release mfsbsd-se-$1 existe déjà : supprimez-la d'abord pour reconstruire"
  fi
  todo="$1"
else
  for v in $supported; do
    at_least "$v" "$MIN_VERSION" || continue
    if published "$v"; then
      echo "$v : déjà publiée" >&2
    else
      echo "$v : à construire" >&2
      todo="$todo $v"
    fi
  done
fi

json=""
for v in $todo; do
  # Affectation seule sur sa ligne : l'échec de vm_release arrête le script.
  vm=$(vm_release "$v")
  latest=false
  at_least "$v" "$newest" && latest=true
  json="$json${json:+,}{\"version\":\"$v\",\"vm\":\"$vm\",\"latest\":$latest}"
done
echo "[$json]"
