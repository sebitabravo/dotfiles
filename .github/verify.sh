#!/usr/bin/env bash
# macOS — auditoria read-only de config/macos/defaults.sh
#
# No escribe nada. Compara el estado real de la maquina contra lo que
# defaults.sh promete y reporta drift. Reemplaza el conteo hardcodeado que
# el README tenia antes ("263 defaults write, 54 secciones"): ese numero se
# desincroniza en cuanto se toca defaults.sh, esto no.
#
# Exit 0: todo en orden. Exit 1: hay drift para revisar.
# Apply:  chmod +x verify.sh && ./verify.sh
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
DEFAULTS_SH="$ROOT/config/macos/defaults.sh"
DRIFT=0

ok() { echo "[OK] $1"; }
warn() {
  echo "[WARN] $1"
  DRIFT=$((DRIFT + 1))
}
skip() { echo "[SKIP] $1"; }
info() { echo "[INFO] $1"; }

echo "=== macOS $(sw_vers -productVersion) ($(uname -m)) ==="

# ── Conteo real del script (defecto: numero hardcodeado en el README) ──
if [ -f "$DEFAULTS_SH" ]; then
  WRITE_COUNT="$(grep -c '^  *defaults write ' "$DEFAULTS_SH" || true)"
  DELETE_COUNT="$(grep -c '^  *defaults delete\|delete_default ' "$DEFAULTS_SH" || true)"
  info "defaults.sh: $WRITE_COUNT 'defaults write', $DELETE_COUNT 'defaults delete'"
else
  warn "defaults.sh no encontrado junto a verify.sh"
fi

echo "--- Tier 2: controles de seguridad (solo lectura) ---"

if grep -q "FileVault is On" < <(fdesetup status 2>/dev/null); then
  ok "FileVault On"
else
  warn "FileVault: revisar con 'sudo fdesetup enable'"
fi

if grep -qi enabled < <(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null); then
  ok "Firewall enabled"
else
  warn "Firewall apagado"
fi

if grep -qi "stealth mode is on" < <(/usr/libexec/ApplicationFirewall/socketfilterfw --getstealthmode 2>/dev/null); then
  ok "Firewall stealth mode on"
else
  warn "Stealth mode apagado"
fi

if grep -qi "enabled" < <(csrutil status 2>/dev/null); then
  ok "SIP enabled"
else
  warn "SIP disabled (decision tuya, no la toca ningun script de este repo)"
fi

if grep -qi "assessments enabled" < <(spctl --status 2>/dev/null); then
  ok "Gatekeeper enabled"
else
  warn "Gatekeeper: revisar con 'spctl --status'"
fi

if [ -f /etc/pam.d/sudo_local ]; then
  ok "Touch ID para sudo configurado (sudo_local)"
else
  skip "Touch ID para sudo no configurado (opcional, requiere macOS 14+)"
fi

if [ "$(stat -f '%Sf' /Volumes)" = "-" ]; then
  ok "/Volumes visible en Finder"
else
  warn "/Volumes oculto: sudo chflags nohidden /Volumes"
fi

if grep -qi "enabled" < <(DevToolsSecurity -status 2>/dev/null); then
  ok "Developer mode (DevToolsSecurity) habilitado"
else
  warn "Developer mode deshabilitado: sudo DevToolsSecurity -enable"
fi

if grep -Eq "powernap[[:space:]]+1" < <(pmset -g custom 2>/dev/null); then
  warn "Power Nap activo: sudo pmset -a powernap 0"
else
  ok "Power Nap desactivado"
fi

if grep -Eq "womp[[:space:]]+0" < <(pmset -g custom 2>/dev/null | awk '/Battery Power/,/AC Power/'); then
  ok "Wake for network access desactivado en bateria (womp=0)"
else
  warn "Wake for network access activo en bateria: sudo pmset -b womp 0"
fi

if grep -Eq "womp[[:space:]]+1" < <(pmset -g custom 2>/dev/null | awk '/AC Power/,0'); then
  ok "Wake for network access activado en AC (womp=1, lock/erase remoto)"
else
  warn "Wake for network access apagado en AC: sudo pmset -c womp 1"
fi

if grep -qi proximitywake < <(pmset -g cap 2>/dev/null); then
  if grep -Eq "proximitywake[[:space:]]+1" < <(pmset -g custom 2>/dev/null); then
    ok "Wake by proximity activado"
  else
    warn "Wake by proximity desactivado: sudo pmset -a proximitywake 1"
  fi
else
  skip "Wake by proximity no expuesto por este hardware (pmset -g cap)"
fi

# autorestart es de los settings que pmset -g solo muestra en "Currently in
# use" cuando la maquina esta en AC. Verificado
# con el cargador puesto en este M3 Air: `pmset -g cap` no lista "autorestart"
# entre las capacidades soportadas por este hardware (a diferencia de un iMac,
# donde si aparece) — el mismo comportamiento no-op que askForPassword en
# screensaver: sudo pmset -a autorestart 1 devuelve exito pero no hace nada
# verificable. No se reporta como drift: pedirte "corre este comando" cuando
# la evidencia dice que no cambia nada seria mentir.
if grep -qi autorestart < <(pmset -g cap 2>/dev/null); then
  if grep -Eq "^[[:space:]]*autorestart[[:space:]]+1$" < <(pmset -g 2>/dev/null); then
    ok "Auto-restart en freeze/corte de luz configurado"
  else
    warn "Auto-restart sin configurar: sudo pmset -a autorestart 1"
  fi
else
  skip "Auto-restart: pmset -g cap no lo lista como capacidad de este hardware (probable no-op, como askForPassword)"
fi

# Pistas de password (CIS Tahoe 2.11.5). Va antes del bloque sudo a proposito:
# /Library/Preferences/com.apple.loginwindow.plist es 0644 root:wheel, asi que
# la lectura no necesita privilegios y el drift se detecta igual en una corrida
# sin sudo. Key ausente = pistas activas, que es el default de Apple.
if [ "$(defaults read /Library/Preferences/com.apple.loginwindow RetriesUntilHint 2>/dev/null || echo unset)" = "0" ]; then
  ok "Pistas de password desactivadas (CIS 2.11.5)"
else
  warn "Pistas de password activas: sudo defaults write /Library/Preferences/com.apple.loginwindow RetriesUntilHint -int 0"
fi

echo "--- Verificaciones que piden sudo (se salta si no se puede) ---"
if sudo -n true 2>/dev/null; then
  if grep -qi "ENABLED" < <(sudo sysadminctl -secureTokenStatus "$(id -un)" 2>&1); then
    ok "Secure Token enabled"
  else
    warn "Secure Token: revisar con 'sysadminctl -secureTokenStatus'"
  fi
  if grep -qi "immediate" < <(sysadminctl -screenLock status 2>&1); then
    ok "Bloqueo de pantalla inmediato"
  else
    warn "Bloqueo de pantalla: revisar en Ajustes > Pantalla bloqueada"
  fi
  if grep -qx "HostName" < <(sudo defaults read /Library/Preferences/com.apple.loginwindow AdminHostInfo 2>/dev/null); then
    ok "Login Window muestra HostName"
  else
    warn "Login Window sin HostName: sudo defaults write /Library/Preferences/com.apple.loginwindow AdminHostInfo HostName"
  fi
  if grep -qi "Off" < <(sudo systemsetup -getremotelogin 2>/dev/null); then
    ok "SSH remoto apagado"
  else
    warn "SSH remoto prendido (puede ser intencional si lo usas para desarrollo)"
  fi
else
  skip "sudo sin cache: correr con 'sudo -v' antes para incluir estos 4 checks"
fi

echo "--- Tier 1: keys de usuario de mayor impacto ---"

if grep -q "^0$" < <(defaults read com.apple.AdLib allowIdentifierForAdvertising 2>/dev/null); then
  ok "IDFA desactivado"
else
  warn "IDFA activo: defaults write com.apple.AdLib allowIdentifierForAdvertising -int 0"
fi

if defaults read NSGlobalDomain NSAppSleepDisabled >/dev/null 2>&1; then
  warn "NSAppSleepDisabled sigue escrito: defaults delete NSGlobalDomain NSAppSleepDisabled"
else
  ok "App Nap en default de Apple (key ausente)"
fi

if grep -q "^1$" < <(defaults read com.apple.dock autohide 2>/dev/null); then
  ok "Dock auto-hide activo"
else
  skip "Dock auto-hide no activo (preferencia, no defecto)"
fi

echo "--- Tier 3: exclusiones de indexado ---"
DEV_EXCLUDE_PATHS=(
  "$HOME/Developer"
  "$HOME/Library/Developer/Xcode/DerivedData"
  "$HOME/Library/Caches"
  "$HOME/.cache"
  "$HOME/go/pkg"
  "$HOME/Library/Containers/com.docker.docker"
)
for p in "${DEV_EXCLUDE_PATHS[@]}"; do
  if [ ! -e "$p" ]; then
    skip "$p no existe"
    continue
  fi
  # El marcador .metadata_never_index no prueba nada: macOS reciente lo ignora.
  # Se mide lo que Spotlight indexó de verdad, igual que defaults.sh.
  # shellcheck disable=SC2016
  _recent="$(mdfind -count -onlyin "$p" 'kMDItemFSCreationDate >= $time.today(-2)' 2>/dev/null || true)"
  case "$_recent" in
    '' | *[!0-9]*) skip "Spotlight: no se pudo medir el indexado de $p" ;;
    0) ok "Spotlight: 0 archivos nuevos indexados en $p (últimos 2 días)" ;;
    *) warn "Spotlight sigue indexando $p ($_recent nuevos en 2 días): agregar en Privacidad de búsqueda" ;;
  esac
  if grep -q "\[Excluded\]" < <(tmutil isexcluded "$p" 2>/dev/null); then
    ok "Time Machine excluye $p"
  else
    warn "Time Machine no excluye $p"
  fi
done

echo "=== $DRIFT item(s) con drift ==="
if [ "$DRIFT" -gt 0 ]; then
  exit 1
fi
exit 0
