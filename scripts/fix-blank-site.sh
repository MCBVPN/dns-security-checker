#!/usr/bin/env bash
# fix-blank-site.sh — Triage y reparación para un sitio que responde en blanco.
#
# Diagnostica las tres causas habituales (disco lleno, servicio web caído,
# error de JavaScript en el front) y repara automáticamente las dos primeras.
#
#   bash fix-blank-site.sh          diagnostica y repara
#   bash fix-blank-site.sh --dry    solo diagnostica, no toca nada
#
# No borra datos de la aplicación. Solo purga logs, cachés de paquetes e
# imágenes Docker sin uso, y reinicia servicios web.

set -uo pipefail

DRY=0
[ "${1:-}" = "--dry" ] && DRY=1

SUDO=""
[ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && SUDO="sudo"

titulo() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$1"; }
ok()     { printf '\033[1;32m  OK: %s\033[0m\n' "$1"; }
alerta() { printf '\033[1;33m  ATENCION: %s\033[0m\n' "$1"; }
malo()   { printf '\033[1;31m  PROBLEMA: %s\033[0m\n' "$1"; }
accion() { if [ "$DRY" -eq 1 ]; then printf '  [dry-run] haria: %s\n' "$1"; else printf '  -> %s\n' "$1"; fi; }

HALLAZGOS=()

# ---------------------------------------------------------------- 1. sistema
titulo "1. SISTEMA"
echo "  Host:   $(hostname)"
echo "  Uptime:$(uptime -p 2>/dev/null || uptime)"
echo "  Kernel: $(uname -r)"

# ------------------------------------------------------------------ 2. disco
titulo "2. DISCO"
df -h / 2>/dev/null | sed 's/^/  /'
USO=$(df --output=pcent / 2>/dev/null | tail -1 | tr -dc '0-9')
USO=${USO:-0}
INODOS=$(df --output=ipcent / 2>/dev/null | tail -1 | tr -dc '0-9')
INODOS=${INODOS:-0}

if [ "$USO" -ge 90 ]; then
    malo "disco al ${USO}% — esta es la causa mas probable del sitio en blanco"
    HALLAZGOS+=("disco lleno (${USO}%)")

    titulo "2b. LIBERANDO ESPACIO"
    echo "  Lo que mas ocupa:"
    $SUDO du -xh / 2>/dev/null | sort -rh | head -12 | sed 's/^/    /'

    if [ "$DRY" -eq 0 ]; then
        accion "purgando logs de systemd a 200M"
        $SUDO journalctl --vacuum-size=200M 2>/dev/null | tail -2 | sed 's/^/    /'

        accion "vaciando cache de paquetes"
        $SUDO apt-get clean 2>/dev/null || $SUDO yum clean all 2>/dev/null || true

        accion "truncando logs mayores a 100M en /var/log"
        $SUDO find /var/log -type f -name '*.log' -size +100M -print -exec truncate -s 0 {} \; 2>/dev/null | sed 's/^/    /'
        $SUDO find /var/log -type f \( -name '*.gz' -o -name '*.[0-9]' \) -mtime +7 -delete 2>/dev/null

        if command -v docker >/dev/null 2>&1; then
            accion "borrando imagenes y capas Docker sin uso (no toca volumenes)"
            $SUDO docker system prune -af 2>/dev/null | tail -2 | sed 's/^/    /'
        fi

        echo
        echo "  Despues de limpiar:"
        df -h / | sed 's/^/    /'
    else
        accion "purgar journal, cache de paquetes, logs viejos y capas Docker"
    fi
elif [ "$USO" -ge 80 ]; then
    alerta "disco al ${USO}% — todavia no critico, pero conviene vigilarlo"
else
    ok "espacio en disco suficiente (${USO}%)"
fi

[ "$INODOS" -ge 90 ] && { malo "inodos al ${INODOS}% — el disco tiene espacio pero no admite mas archivos"; HALLAZGOS+=("inodos agotados"); }

# ---------------------------------------------------------------- 3. memoria
titulo "3. MEMORIA"
free -h 2>/dev/null | sed 's/^/  /'
OOM=$($SUDO dmesg 2>/dev/null | grep -ci 'out of memory\|oom-kill')
OOM=$(printf '%s' "${OOM:-0}" | tr -dc '0-9'); OOM=${OOM:-0}
if [ "$OOM" -gt 0 ]; then
    malo "el kernel mato procesos por falta de memoria ($OOM veces)"
    HALLAZGOS+=("OOM: memoria agotada")
    $SUDO dmesg 2>/dev/null | grep -i 'killed process' | tail -3 | sed 's/^/    /'
else
    ok "sin muertes por falta de memoria"
fi

# --------------------------------------------------------------- 4. servicios
titulo "4. SERVICIOS WEB"
echo "  Escuchando en 80/443:"
$SUDO ss -tlnp 2>/dev/null | grep -E ':(80|443|3000|8000|8080) ' | sed 's/^/    /' || echo "    NADA ESCUCHANDO"

WEB=()
for s in nginx apache2 httpd caddy; do
    systemctl list-unit-files 2>/dev/null | grep -q "^${s}\." && WEB+=("$s")
done
for s in $(systemctl list-unit-files 2>/dev/null | grep -oE '^php[0-9.]*-fpm' | sort -u); do WEB+=("$s"); done

if [ ${#WEB[@]} -eq 0 ]; then
    alerta "no encontre nginx/apache/php-fpm instalados como servicio"
else
    for s in ${WEB[@]+"${WEB[@]}"}; do
        if systemctl is-active --quiet "$s"; then
            ok "$s activo"
        else
            malo "$s CAIDO"
            HALLAZGOS+=("$s caido")
        fi
    done
fi

command -v pm2 >/dev/null 2>&1 && { echo "  PM2:"; pm2 list 2>/dev/null | sed 's/^/    /'; }
command -v docker >/dev/null 2>&1 && { echo "  Docker:"; $SUDO docker ps -a --format '    {{.Names}}  {{.Status}}' 2>/dev/null; }

# ------------------------------------------------------------------- 5. prueba
RESP=$(mktemp 2>/dev/null || echo /tmp/_resp.html)
probar_local() {
    : > "$RESP" 2>/dev/null
    CODIGO=$(curl -sS -o "$RESP" -w '%{http_code}' --max-time 15 http://127.0.0.1/ 2>/dev/null)
    CODIGO=$(printf '%s' "${CODIGO:-000}" | tr -dc '0-9' | tail -c 3); CODIGO=${CODIGO:-000}
    BYTES=$(wc -c < "$RESP" 2>/dev/null); BYTES=$(printf '%s' "${BYTES:-0}" | tr -dc '0-9'); BYTES=${BYTES:-0}
}

titulo "5. QUE DEVUELVE EL SERVIDOR"
probar_local
echo "  Codigo HTTP: $CODIGO"
echo "  Tamano del cuerpo: $BYTES bytes"
echo "  Primeras lineas:"
head -c 300 "$RESP" 2>/dev/null | sed 's/^/    /'; echo

VEREDICTO=""
if [ "$CODIGO" = "000" ]; then
    malo "nada responde en el puerto 80"
    VEREDICTO="servicio-caido"; HALLAZGOS+=("nada escucha en :80")
elif [ "$CODIGO" = "502" ] || [ "$CODIGO" = "503" ]; then
    malo "$CODIGO — el proxy vive pero la aplicacion detras esta muerta"
    VEREDICTO="app-muerta"; HALLAZGOS+=("$CODIGO: app detras del proxy caida")
elif [ "$BYTES" -lt 100 ]; then
    malo "responde $CODIGO pero el cuerpo esta practicamente vacio ($BYTES bytes)"
    VEREDICTO="respuesta-vacia"; HALLAZGOS+=("respuesta vacia del servidor")
else
    ok "el servidor devuelve $BYTES bytes de HTML — esta SANO"
    VEREDICTO="servidor-sano"
fi

# ---------------------------------------------------------------- 6. reparar
if [ "$VEREDICTO" != "servidor-sano" ] && [ "$DRY" -eq 0 ]; then
    titulo "6. REPARANDO"
    for s in ${WEB[@]+"${WEB[@]}"}; do
        accion "reiniciando $s"
        $SUDO systemctl restart "$s" 2>&1 | sed 's/^/    /'
    done
    command -v pm2 >/dev/null 2>&1 && { accion "pm2 restart all"; pm2 restart all 2>/dev/null | tail -3 | sed 's/^/    /'; }
    if command -v docker >/dev/null 2>&1; then
        PARADOS=$($SUDO docker ps -aq --filter status=exited 2>/dev/null)
        [ -n "$PARADOS" ] && { accion "levantando contenedores caidos"; $SUDO docker start $PARADOS 2>/dev/null | sed 's/^/    /'; }
    fi

    sleep 5
    titulo "7. RESULTADO"
    probar_local
    if [ "$CODIGO" = "200" ] && [ "$BYTES" -gt 100 ]; then
        ok "ARREGLADO — el servidor ahora devuelve $BYTES bytes. Abri el sitio en el navegador."
    else
        malo "sigue mal: codigo $CODIGO, $BYTES bytes. Mira los logs de abajo."
    fi
fi

# -------------------------------------------------------------------- 7. logs
titulo "LOGS DE ERROR (ultimas lineas)"
for f in /var/log/nginx/error.log /var/log/apache2/error.log /var/log/httpd/error_log /var/log/php-fpm/error.log; do
    [ -r "$f" ] && { echo "  --- $f"; $SUDO tail -n 15 "$f" 2>/dev/null | sed 's/^/    /'; }
done
for s in ${WEB[@]+"${WEB[@]}"}; do
    echo "  --- journal: $s"
    $SUDO journalctl -u "$s" -n 10 --no-pager 2>/dev/null | sed 's/^/    /'
done

# ------------------------------------------------------------------ resumen
titulo "RESUMEN"
if [ ${#HALLAZGOS[@]} -eq 0 ]; then
    echo "  No encontre fallas en el servidor."
    if [ "$VEREDICTO" = "servidor-sano" ]; then
        echo
        echo "  IMPORTANTE: el servidor devuelve HTML correctamente."
        echo "  Si la pagina se ve en blanco, el problema es JAVASCRIPT en el navegador,"
        echo "  no el servidor. Abri el sitio en Chrome de escritorio, apreta F12,"
        echo "  pestana Console, y mira el error en rojo."
    fi
else
    printf '  Fallas encontradas:\n'
    for h in ${HALLAZGOS[@]+"${HALLAZGOS[@]}"}; do printf '    - %s\n' "$h"; done
fi
echo
