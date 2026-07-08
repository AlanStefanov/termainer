#!/usr/bin/env bash
# publish.sh — Script local de publicación para Termainer
# NO commitear: está en .gitignore
#
# Uso:
#   bash publish.sh            → publica todo (Docker + PyPI + Homebrew)
#   bash publish.sh docker     → solo Docker
#   bash publish.sh pypi       → solo PyPI
#   bash publish.sh brew       → solo Homebrew
#
# Requisitos:
#   - docker   instalado y con sesión activa (docker login)
#   - twine    instalado y configurado (~/.pypirc, keyring o env vars)
#   - gh       instalado y autenticado (gh auth login)
#   - El repo homebrew-termainer debe existir en tu cuenta de GitHub

set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${ROOT_DIR}"

# ────────────────────────────────────────────────────────────
# CONFIGURACIÓN — editar según tus credenciales locales
# ────────────────────────────────────────────────────────────

DOCKERHUB_USER="alanstefanov"
DOCKER_IMAGE="${DOCKERHUB_USER}/termainer"

HOMEBREW_REPO="AlanStefanov/homebrew-termainer"
HOMEBREW_FORMULA_PATH="Formula/termainer.rb"

# ────────────────────────────────────────────────────────────
# Detectar versión desde pyproject.toml
# ────────────────────────────────────────────────────────────

PYTHON="${ROOT_DIR}/venv/bin/python3"
[ -x "${PYTHON}" ] || PYTHON=python3

VERSION=$("${PYTHON}" -c "import tomllib; print(tomllib.load(open('pyproject.toml','rb'))['project']['version'])")
SOURCE_VERSION=$("${PYTHON}" -c "import pathlib, re; text=pathlib.Path('src/termainer/version.py').read_text(); print(re.search(r'VERSION\s*=\s*[\"\']([^\"\']+)[\"\']', text).group(1))")
PROJECT_NAME=$("${PYTHON}" -c "import tomllib; print(tomllib.load(open('pyproject.toml','rb'))['project']['name'])")

if [ "${VERSION}" != "${SOURCE_VERSION}" ]; then
  echo "ERROR: pyproject.toml (${VERSION}) y src/termainer/version.py (${SOURCE_VERSION}) no coinciden."
  exit 1
fi

echo "==> Versión detectada: ${VERSION}"

# --- Verificar consistencia de imports VERSION/VERSION_DISPLAY ---
echo "--> Verificando consistencia de imports..."
IMPORT_FILES=(
  "src/termainer/app.py"
  "src/termainer/ui/dashboard.py"
  "src/termainer/ui/environment.py"
  "src/termainer/ui/home.py"
  "src/termainer/ui/splash.py"
)
for f in "${IMPORT_FILES[@]}"; do
  if ! grep -q "from \.\+version import" "${f}"; then
    echo "ERROR: ${f} no importa de version.py"
    exit 1
  fi
done
echo "    Imports OK"

# Verificar que VERSION_DISPLAY se pueda importar
"${PYTHON}" -c "from termainer.version import VERSION, VERSION_DISPLAY; print(f'  VERSION={VERSION}, VERSION_DISPLAY={VERSION_DISPLAY}')" 2>/dev/null || {
  echo "ERROR: no se puede importar VERSION/VERSION_DISPLAY desde termainer.version"
  exit 1
}
echo "    VERSION/VERSION_DISPLAY OK"

STEP="${1:-all}"

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "ERROR: falta el comando requerido: $1"
    exit 1
  fi
}

preflight_common() {
  require_command git
  require_command curl
  require_command sha256sum
  "${PYTHON}" -m build --version >/dev/null 2>&1 || {
    echo "ERROR: falta build en ${PYTHON}. Instalá con: ${PYTHON} -m pip install build twine"
    exit 1
  }
  "${PYTHON}" -m twine --version >/dev/null 2>&1 || {
    echo "ERROR: falta twine en ${PYTHON}. Instalá con: ${PYTHON} -m pip install build twine"
    exit 1
  }
}

preflight_docker() {
  require_command docker
  docker info >/dev/null 2>&1 || {
    echo "ERROR: Docker no está corriendo o no tenés permisos para usarlo."
    exit 1
  }
}

preflight_brew() {
  require_command gh
  gh auth status >/dev/null 2>&1 || {
    echo "ERROR: gh no está autenticado. Corré: gh auth login"
    exit 1
  }
  if ! gh repo view "${HOMEBREW_REPO}" >/dev/null 2>&1; then
    echo "ERROR: no existe o no tenés acceso al repo ${HOMEBREW_REPO}"
    exit 1
  fi
}

py_dist_url() {
  echo "https://files.pythonhosted.org/packages/source/${PROJECT_NAME:0:1}/${PROJECT_NAME}/${PROJECT_NAME}-${VERSION}.tar.gz"
}

wait_for_pypi() {
  local tarball_url
  tarball_url=$(py_dist_url)

  echo "--> Esperando ${PROJECT_NAME}==${VERSION} en PyPI..."
  for attempt in $(seq 1 18); do
    if curl -fsI "${tarball_url}" >/dev/null 2>&1; then
      echo "    PyPI listo"
      return
    fi
    echo "    Todavía no aparece (${attempt}/18); reintentando..."
    sleep 10
  done

  echo "ERROR: ${PROJECT_NAME}==${VERSION} todavía no aparece en PyPI."
  exit 1
}

ensure_formula_exists() {
  local formula=$1

  if [ -f "${formula}" ]; then
    return
  fi

  echo "--> Creando ${HOMEBREW_FORMULA_PATH}..."
  mkdir -p "$(dirname "${formula}")"
  cat > "${formula}" <<EOF
# version: ${VERSION}

class Termainer < Formula
  include Language::Python::Virtualenv

  desc "Container observability and operations directly from your terminal"
  homepage "https://github.com/AlanStefanov/termainer"
  url "$(py_dist_url)"
  sha256 "PLACEHOLDER_SHA256"
  license "MIT"

  depends_on "python@3.11"

  def install
    virtualenv_create(libexec, "python3.11")
    system libexec/"bin/pip", "install", buildpath
    bin.install_symlink libexec/"bin/termainer"
  end

  test do
    assert_match "termainer", shell_output("#{bin}/termainer --help")
  end
end
EOF
}

# ────────────────────────────────────────────────────────────
# 1. Docker
# ────────────────────────────────────────────────────────────

publish_docker() {
  echo ""
  echo "─── Docker ─────────────────────────────────────────────"
  preflight_docker

  echo "--> Construyendo imagen..."
  docker build -t "${DOCKER_IMAGE}:latest" .

  echo "--> Pusheando ${DOCKER_IMAGE}:latest..."
  docker push "${DOCKER_IMAGE}:latest"

  echo "--> Docker: OK"
}

# ────────────────────────────────────────────────────────────
# 2. PyPI
# ────────────────────────────────────────────────────────────

publish_pypi() {
  echo ""
  echo "─── PyPI ────────────────────────────────────────────────"
  preflight_common

  echo "--> Limpiando dist/ anterior..."
  rm -rf dist/ build/

  echo "--> Construyendo paquete..."
  "${PYTHON}" -m build

  echo "--> Subiendo a PyPI..."
  "${PYTHON}" -m twine upload --skip-existing dist/*

  echo "--> PyPI: OK"
}

# ────────────────────────────────────────────────────────────
# 3. Homebrew tap
# ────────────────────────────────────────────────────────────

publish_brew() {
  echo ""
  echo "─── Homebrew ────────────────────────────────────────────"
  preflight_common
  preflight_brew
  wait_for_pypi

  TARBALL_URL=$(py_dist_url)

  echo "--> Calculando SHA256 del tarball en PyPI..."
  SHA256=$(curl -fsSL "${TARBALL_URL}" | sha256sum | cut -d' ' -f1)
  echo "    URL:    ${TARBALL_URL}"
  echo "    SHA256: ${SHA256}"

  TMPDIR=$(mktemp -d)
  trap "rm -rf ${TMPDIR}" EXIT

  echo "--> Clonando ${HOMEBREW_REPO}..."
  gh repo clone "${HOMEBREW_REPO}" "${TMPDIR}/tap"

  FORMULA="${TMPDIR}/tap/${HOMEBREW_FORMULA_PATH}"
  ensure_formula_exists "${FORMULA}"

  echo "--> Parcheando formula..."
  sed -i "s|  url \".*\"|  url \"${TARBALL_URL}\"|"       "${FORMULA}"
  sed -i "s|  sha256 \".*\"|  sha256 \"${SHA256}\"|"      "${FORMULA}"
  sed -i "s|# version:.*|# version: ${VERSION}|"          "${FORMULA}"

  echo "--> Commiteando y pusheando..."
  cd "${TMPDIR}/tap"
  git config user.name  "publish.sh"
  git config user.email "dev@local"
  git add "${HOMEBREW_FORMULA_PATH}"
  git diff --cached --quiet && echo "    Sin cambios en la formula" && return
  git commit -m "chore: bump termainer to v${VERSION}"
  git push

  echo "--> Homebrew: OK"
}

# ────────────────────────────────────────────────────────────
# Ejecutar según argumento
# ────────────────────────────────────────────────────────────

case "${STEP}" in
  docker) publish_docker ;;
  pypi)   publish_pypi ;;
  brew)   publish_brew ;;
  all)
    publish_docker
    publish_pypi
    publish_brew
    echo ""
    echo "==> Publicación completa para v${VERSION}"
    ;;
  *)
    echo "Uso: bash publish.sh [all|docker|pypi|brew]"
    exit 1
    ;;
esac
