#!/usr/bin/env bash
# Installatie development-pc - Linux Mint 27 Cinnamon (Ubuntu 26.04, amd64)
# Versie: 24
# Uitvoeren als gewone gebruiker: bash Installeer_devpc_mint_v24.sh
# Eén installatieroute per onderdeel. Bij een fout stopt het script met een overzicht.

set -eo pipefail
set +x

if [[ $EUID -eq 0 ]]; then
    echo 'Start als gewone gebruiker, niet met sudo.'
    exit 1
fi

# Log alle terminaluitvoer via een pseudoterminal (geen tee-pipe).
# Start het script eenmaal opnieuw binnen script; elke uitvoering krijgt een eigen log.
if [[ ${DEVPC_MINT_LOG_ACTIVE:-} != 1 ]]; then
    logfile=$(mktemp "$HOME/installatie-devpc-v24-$(date +%Y%m%d-%H%M%S)-XXXXXX.log")
    printf 'Logbestand: %s\n' "$logfile"
    printf -v command 'exec bash %q' "$(realpath -- "${BASH_SOURCE[0]}")"
    exec env DEVPC_MINT_LOG_ACTIVE=1 SHELL=/bin/bash script -q -e -f -c "$command" "$logfile"
fi
unset DEVPC_MINT_LOG_ACTIVE

unset sql_setup_password
sql_setup_password="${MSSQL_SA_PASSWORD:-}"
unset MSSQL_SA_PASSWORD
export DEBIAN_FRONTEND=noninteractive
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export PATH="$HOME/.local/bin:$HOME/.dotnet/tools:$PATH"

# =============================================================================
# Installatieoverzicht en pakketbeheer
# Vervangt Chocolatey en PowerShell-installatiecommando's.
# =============================================================================

summary=$(mktemp)
work=$(mktemp -d)
cache="${XDG_CACHE_HOME:-$HOME/.cache}/devpc-mint"
mkdir -p "$cache"
current=''
record() { printf '%-48s %-18s %s\n' "$1" "$2" "${3:-}" >> "$summary"; }
finish() {
    local rc=$?
    if [[ -n "$current" ]]; then record "$current" 'Mislukt/afgebroken' "Exitcode $rc"; fi
    printf '\n%-48s %-18s %s\n' 'ONDERDEEL' 'STATUS' 'VERSIE / OPMERKING'
    cat "$summary"
    printf "\nAantal afgeronde onderdelen: %s\n" "$(grep -vc "Mislukt/afgebroken" "$summary" || true)"
    printf '\nExitcode: %s\n' "$rc"
    if (( rc != 0 )); then echo 'Niet-bereikte onderdelen zijn niet uitgevoerd. Verhelp de fout en start opnieuw.'; fi
    rm -rf -- "$work"
    rm -f -- "$summary"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
run() {
    current="$1"
    shift
    echo "=== $current ==="
    "$@"
    record "$current" 'Uitgevoerd'
    current=''
}
apt_version() {
    dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null | awk '$1=="installed"{print $2}' || true
}
install_apt() {
    local package before after status
    for package in "$@"; do
        current="$package"
        before=$(apt_version "$package")
        sudo DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 --no-remove install -y "$package"
        after=$(apt_version "$package")
        if [[ -z "$before" ]]; then status='Geinstalleerd'
        elif [[ "$before" != "$after" ]]; then status='Bijgewerkt'
        else status='Al aanwezig'; fi
        record "$package" "$status" "$after"
        current=''
    done
}
# Systeembibliotheken en OS-afhankelijkheden: alleen installeren als ze ontbreken.
# Laat updates van bestaande systeempakketten aan Linux Mint Updatebeheer over.
install_apt_missing() {
    local package installed
    for package in "$@"; do
        installed=$(apt_version "$package")
        if [[ -n "$installed" ]]; then
            record "$package" 'Al aanwezig' "$installed (systeemupdate overgeslagen)"
        else
            install_apt "$package"
        fi
    done
}

# Conditional HTTP-download: alleen een nieuw bestand opslaan als de server het gewijzigde bestand terugstuurt.
fetch_if_changed() {
    local url="$1" target="$2" http
    local -a condition=()
    if [[ -s "$target" && -s "$target.etag" ]]; then
        condition=(--etag-compare "$target.etag")
    elif [[ -s "$target" ]]; then
        condition=(--time-cond "$target")
    fi
    http=$(curl -fsSL --remote-time "${condition[@]}" --etag-save "$work/download.etag" \
        -w '%{http_code}' -o "$work/download.tmp" "$url")
    if [[ "$http" != 304 ]]; then
        mv "$work/download.tmp" "$target"
        mv "$work/download.etag" "$target.etag"
    else
        if [[ -s "$work/download.etag" ]]; then mv "$work/download.etag" "$target.etag"; fi
        echo "Ongewijzigd: $(basename "$target")"
    fi
    rm -f "$work/download.tmp" "$work/download.etag"
}

# Voeg alleen een nog ontbrekende officiële pakketbron toe, met eigen ondertekeningssleutel.
repo() {
    local url="$1" keyurl="$2" key="$3" source="$4" entry="$5"
    if ! grep -RqsF "$url" /etc/apt/sources.list /etc/apt/sources.list.d; then
        curl -fsSL "$keyurl" | sudo gpg --batch --yes --dearmor -o "$key"
        printf '%s\n' "$entry" | sudo tee "$source" >/dev/null
    fi
}

sudo -v
mkdir -p "$HOME/Data" "$HOME/Software" "$HOME/Dev" "$HOME/.local/bin"

# Herstel Spotify's bekende unsigned-by pakketbron vóór apt update.
spotify_source() {
    if [[ ! -s /usr/share/keyrings/spotify-archive-keyring.gpg ]]; then
        curl -fsSL https://download.spotify.com/debian/pubkey_5384CE82BA52C83A.asc |
            sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/spotify-archive-keyring.gpg
    fi
    echo 'deb [arch=amd64 signed-by=/usr/share/keyrings/spotify-archive-keyring.gpg] https://repository.spotify.com stable non-free' |
        sudo tee /etc/apt/sources.list.d/spotify.list >/dev/null
    # Verwijder uitsluitend de dubbele bron uit eerdere versies van dit script.
    sudo rm -f /etc/apt/sources.list.d/spotify-devpc.list
}
run 'Spotify-pakketbron' spotify_source
run 'APT-pakketlijsten' sudo apt-get update

# =============================================================================
# Desktopprogramma's
# Vervangt Notepad++ (Geany, Notepad Next), Paint.NET (Pinta), TreeSize (Baobab),
# mRemoteNG (Remmina), KeePass (KeePassXC), FileZilla, Calibre, Microsoft Office
# (ONLYOFFICE Desktop), Spotify en Signal. Flatpak voor Pinta, Notepad Next en Obsidian.
# =============================================================================
install_apt_missing ca-certificates
install_apt curl gnupg git gh geany baobab remmina keepassxc filezilla calibre flatpak
signal_source() {
    local key=/usr/share/keyrings/signal-desktop-keyring.gpg
    local source=/etc/apt/sources.list.d/signal-desktop.sources
    if [[ ! -s "$key" ]]; then
        curl -fsSL https://updates.signal.org/desktop/apt/keys.asc |
            gpg --dearmor > "$work/signal-desktop-keyring.gpg"
        sudo install -m 0644 "$work/signal-desktop-keyring.gpg" "$key"
    fi
    if ! grep -RqsF https://updates.signal.org/desktop/apt /etc/apt/sources.list /etc/apt/sources.list.d; then
        curl -fsSL https://updates.signal.org/static/desktop/apt/signal-desktop.sources \
            -o "$work/signal-desktop.sources"
        sudo install -m 0644 "$work/signal-desktop.sources" "$source"
    fi
}
run 'Signal-pakketbron' signal_source
run 'ONLYOFFICE-pakketbron' repo https://download.onlyoffice.com/repo/debian \
    https://download.onlyoffice.com/GPG-KEY-ONLYOFFICE /usr/share/keyrings/onlyoffice-devpc.gpg \
    /etc/apt/sources.list.d/onlyoffice-devpc.list \
    'deb [arch=amd64 signed-by=/usr/share/keyrings/onlyoffice-devpc.gpg] https://download.onlyoffice.com/repo/debian squeeze main'
run 'APT-pakketlijsten Signal en ONLYOFFICE' sudo apt-get update
install_apt onlyoffice-desktopeditors
install_apt signal-desktop
install_apt spotify-client
run 'Spotify-pakketbron na installatie' spotify_source
run 'Flathub' sudo flatpak remote-add --system --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
run 'Pinta' sudo flatpak install --system --or-update --noninteractive -y flathub com.github.PintaProject.Pinta
run 'Notepad Next' sudo flatpak install --system --or-update --noninteractive -y flathub com.github.dail8859.NotepadNext
run 'Obsidian' sudo flatpak install --system --or-update --noninteractive -y flathub md.obsidian.Obsidian

# =============================================================================
# Google Fonts en Cinnamon
# Installeert Inter, Inter Tight, Open Sans en JetBrains Mono voor de huidige gebruiker.
# Open Sans voor desktop/documenten; JetBrains Mono als standaard monospace-lettertype.
# Schermschaling blijft ongewijzigd.
# =============================================================================
install_apt fontconfig
google_font() {
    local family="$1" regular="$2" italic="$3"
    local dir="$HOME/.local/share/fonts/GoogleFonts/$family"
    local base="https://raw.githubusercontent.com/google/fonts/main/ofl/$family"
    mkdir -p "$dir"
    fetch_if_changed "$base/$regular" "$dir/Regular.ttf"
    fetch_if_changed "$base/$italic" "$dir/Italic.ttf"
    fetch_if_changed "$base/OFL.txt" "$dir/OFL.txt"
}
run 'Inter' google_font inter 'Inter%5Bopsz,wght%5D.ttf' 'Inter-Italic%5Bopsz,wght%5D.ttf'
run 'Inter Tight' google_font intertight 'InterTight%5Bwght%5D.ttf' 'InterTight-Italic%5Bwght%5D.ttf'
run 'Open Sans' google_font opensans 'OpenSans%5Bwdth,wght%5D.ttf' 'OpenSans-Italic%5Bwdth,wght%5D.ttf'
run 'JetBrains Mono' google_font jetbrainsmono 'JetBrainsMono%5Bwght%5D.ttf' 'JetBrainsMono-Italic%5Bwght%5D.ttf'
set_desktop_fonts() {
    # Ook applicaties die de generieke Fontconfig-familie monospace gebruiken.
    local conf="${XDG_CONFIG_HOME:-$HOME/.config}/fontconfig/conf.d"
    mkdir -p "$conf"
    cat > "$conf/60-jetbrains-mono.conf" <<'FONTCONFIG'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
    <alias binding="strong">
        <family>monospace</family>
        <prefer><family>JetBrains Mono</family></prefer>
    </alias>
</fontconfig>
FONTCONFIG
    fc-cache -f
    gsettings set org.cinnamon.desktop.interface font-name 'Open Sans 10'
    gsettings set org.nemo.desktop font 'Open Sans 10'
    gsettings set org.gnome.desktop.interface font-name 'Open Sans 10'
    gsettings set org.gnome.desktop.interface document-font-name 'Open Sans 10'
    gsettings set org.cinnamon.desktop.wm.preferences titlebar-font 'Open Sans Bold 10'
    gsettings set org.gnome.desktop.interface monospace-font-name 'JetBrains Mono 10'
}
run 'Desktoplettertypen (Open Sans / JetBrains Mono)' set_desktop_fonts

# =============================================================================
# Python, terminal en systeembeheer
# Vervangt Python, Cmder (Bash/tmux), Sysinternals (htop/lsof),
# GitHub Desktop (Git/VS Code), curl en build-tools.
# =============================================================================
install_apt_missing libatomic1
install_apt python3 python3-pip python3-venv tmux htop lsof build-essential

# =============================================================================
# Webapps
# Vervangt WhatsApp Desktop en Teams Desktop via Mint Webapp Manager.
# Firefox voor WhatsApp, Chrome voor Teams (reeds geïnstalleerd).
# =============================================================================
install_apt webapp-manager
webapp() {
    /usr/bin/python3 - "$1" "$2" "$3" <<'PYTHON'
import sys
from urllib.parse import urlparse
sys.path.insert(0, "/usr/lib/webapp-manager")
from common import WebAppManager

name, url, browser_name = sys.argv[1:]
manager = WebAppManager()
domains = {urlparse(url).hostname}
if name == "Microsoft Teams":
    domains.add("teams.cloud.microsoft")
if any(urlparse(app.url).hostname in domains for app in manager.get_webapps()):
    print(name + " is al aanwezig.")
else:
    browser = next(b for b in manager.get_supported_browsers() if b.name == browser_name)
    manager.create_webapp(name, name + " Web", url, "internet-chat", "Network", browser, "", True, False)
PYTHON
}
run 'WhatsApp Web' webapp WhatsApp https://web.whatsapp.com Firefox
run 'Microsoft Teams Web' webapp 'Microsoft Teams' https://teams.microsoft.com/ Chrome

# =============================================================================
# Node.js / Angular / Nx
# NVM, nieuwste Node.js LTS, Angular CLI en Nx CLI voor SoberCheck.
# =============================================================================
export NVM_DIR="$HOME/.nvm"
nvm_version=''
if [[ -s "$NVM_DIR/nvm.sh" ]]; then
    . "$NVM_DIR/nvm.sh"
    nvm_version=$(nvm --version)
fi
if [[ -n "$nvm_version" ]] && dpkg --compare-versions "$nvm_version" ge 0.42.0; then
    record NVM 'Al aanwezig' "$nvm_version"
else
    run 'NVM' bash -o pipefail -c 'curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.42.0/install.sh | bash'
    . "$NVM_DIR/nvm.sh"
fi
run 'Node.js (LTS)' nvm install --lts
nvm alias default 'lts/*'

# Vergelijk de geïnstalleerde npm-versie met de latest-tag voordat npm iets installeert.
npm_global() {
    local package="$1" installed latest
    current="$package"
    installed=$(node -e 'try { console.log(require(process.argv[1]).version) } catch (e) { if (e.code !== "MODULE_NOT_FOUND") throw e }' "$(npm root -g)/$package/package.json")
    latest=$(npm view "$package@latest" version)
    if [[ "$installed" == "$latest" ]]; then
        record "$package" 'Al aanwezig' "$installed"
    else
        npm install -g "$package@$latest"
        if [[ -n "$installed" ]]; then record "$package" 'Bijgewerkt' "$latest"
        else record "$package" 'Geinstalleerd' "$latest"; fi
    fi
    current=''
}
npm_global @angular/cli
npm_global nx

# =============================================================================
# Visual Studio Code en extensies
# Vervangt VS Enterprise, PowerShell, C#, SSMS/SSDT, Java, GitLens, Prettier,
# Angular Essentials, Nx Console, Codex, Claude Code, MAUI en Aspire.
# =============================================================================
run 'VS Code-pakketbron' repo https://packages.microsoft.com/repos/code \
    https://packages.microsoft.com/keys/microsoft.asc /usr/share/keyrings/microsoft.gpg \
    /etc/apt/sources.list.d/vscode.list \
    'deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft.gpg] https://packages.microsoft.com/repos/code stable main'
run 'APT-pakketlijsten VS Code' sudo apt-get update
install_apt code

# Pas alleen de twee fontinstellingen aan; behoud bestaande JSONC-instellingen en commentaar.
set_vscode_fonts() {
    local settings="${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/settings.json"
    mkdir -p "$(dirname "$settings")"
    # Hergebruik de kleine JSONC-helper tussen uitvoeringen.
    if [[ ! -f "$cache/jsonc/node_modules/jsonc-parser/package.json" ]]; then
        mkdir -p "$cache/jsonc"
        npm install --prefix "$cache/jsonc" --no-save --no-audit --no-fund --ignore-scripts jsonc-parser@3.3.1
    fi
    node - "$cache/jsonc/node_modules/jsonc-parser" "$settings" <<'NODE'
const fs = require("node:fs");
const { parse, modify, applyEdits } = require(process.argv[2]);
const file = process.argv[3];
const original = fs.existsSync(file) ? fs.readFileSync(file, "utf8") : "{}\n";
let text = original;
const errors = [];
const settings = parse(text, errors, { allowTrailingComma: true, allowEmptyContent: true });
if (errors.length || (settings !== undefined && (!settings || Array.isArray(settings) || typeof settings !== "object"))) {
    throw new Error("Ongeldige VS Code-instellingen; bestaande bestand blijft ongewijzigd.");
}
for (const key of ["editor.fontFamily", "terminal.integrated.fontFamily"]) {
    if (settings?.[key] === "'JetBrains Mono', monospace") continue;
    text = applyEdits(text, modify(text, [key], "'JetBrains Mono', monospace", {
        formattingOptions: { tabSize: 4, insertSpaces: true }
    }));
}
if (text !== original) fs.writeFileSync(file, text);
NODE
}
run 'VS Code-lettertype (JetBrains Mono)' set_vscode_fonts

for extension in ms-vscode.PowerShell ms-dotnettools.csharp ms-mssql.mssql \
    vscjava.vscode-java-pack eamodio.gitlens esbenp.prettier-vscode \
    johnpapa.angular-essentials nrwl.angular-console openai.chatgpt anthropic.claude-code \
    ms-dotnettools.dotnet-maui microsoft-aspire.aspire-vscode \
    mads-hartmann.bash-ide-vscode; do
    run "VS Code: $extension" code --install-extension "$extension"
done

# =============================================================================
# Azure CLI
# Vervangt Azure CLI op Windows. Officiële Microsoft APT-bron voor Ubuntu 26.04.
# Geen automatische Azure-aanmelding; az login gebeurt handmatig.
# =============================================================================
run 'Azure CLI-pakketbron' repo https://packages.microsoft.com/repos/azure-cli \
    https://packages.microsoft.com/keys/microsoft.asc /usr/share/keyrings/azure-cli-devpc.gpg \
    /etc/apt/sources.list.d/azure-cli-devpc.list \
    'deb [arch=amd64 signed-by=/usr/share/keyrings/azure-cli-devpc.gpg] https://packages.microsoft.com/repos/azure-cli/ resolute main'
run 'APT-pakketlijsten Azure CLI' sudo apt-get update
install_apt azure-cli

# =============================================================================
# AI CLI's
# Officiële installers. Geen automatische start of aanmelding van Codex.
# =============================================================================
# De ingebouwde updaters downloaden alleen als er een nieuwe release is.
cli_update() {
    local label="$1" cli="$2" before after
    current="$label"
    before=$("$cli" --version)
    CODEX_NON_INTERACTIVE=1 "$cli" update </dev/null
    after=$("$cli" --version)
    if [[ "$before" == "$after" ]]; then record "$label" 'Al aanwezig' "$after"
    else record "$label" 'Bijgewerkt' "$after"; fi
    current=''
}
if command -v codex >/dev/null; then
    cli_update 'Codex CLI' codex
else
    run 'Codex CLI' bash -c 'curl -fsSL https://chatgpt.com/codex/install.sh -o "$1/codex.sh" && CODEX_NON_INTERACTIVE=1 sh "$1/codex.sh" </dev/null' _ "$work"
fi
if command -v claude >/dev/null; then
    cli_update 'Claude Code CLI' claude
else
    run 'Claude Code CLI' bash -c 'curl -fsSL https://claude.ai/install.sh -o "$1/claude.sh" && bash "$1/claude.sh" </dev/null' _ "$work"
fi

# =============================================================================
# .NET / EF Core / NSwag
# SDK 10 en 11; .NET en ASP.NET Core runtimes 8 en 9, rechtstreeks van Microsoft.
# Vervangt Visual Studio .NET-workloads, EF CLI en NSwag Studio (CLI).
# Gebruik de Microsoft-installatie via DOTNET_ROOT en PATH.
# =============================================================================
# Systeemafhankelijkheden voor de handmatige .NET-installatie op Ubuntu 26.04.
dotnet_dependencies=(ca-certificates libbrotli1 libc6 libgcc-s1 libgssapi-krb5-2 libicu78 libssl3t64 libstdc++6 tzdata zlib1g)
install_apt_missing "${dotnet_dependencies[@]}"
# De Microsoft-installer registreert deze afhankelijkheden niet bij APT.
run '.NET-systeemafhankelijkheden behouden' sudo apt-mark manual "${dotnet_dependencies[@]}"
export DOTNET_ROOT="$HOME/.dotnet"
run 'Microsoft .NET-installer' fetch_if_changed https://dot.net/v1/dotnet-install.sh "$cache/dotnet-install.sh"
# De ASP.NET Core runtime-distributie bevat ook Microsoft.NETCore.App.
run 'Microsoft runtime 8' bash "$cache/dotnet-install.sh" --channel 8.0 --runtime aspnetcore --install-dir "$DOTNET_ROOT" --skip-non-versioned-files
run 'Microsoft runtime 9' bash "$cache/dotnet-install.sh" --channel 9.0 --runtime aspnetcore --install-dir "$DOTNET_ROOT" --skip-non-versioned-files
run 'Microsoft SDK 10' bash "$cache/dotnet-install.sh" --channel 10.0 --install-dir "$DOTNET_ROOT" --skip-non-versioned-files
run 'Microsoft SDK 11' bash "$cache/dotnet-install.sh" --channel 11.0 --install-dir "$DOTNET_ROOT"
export PATH="$DOTNET_ROOT:$DOTNET_ROOT/tools:$PATH"
hash -r

verify_microsoft_dotnet() {
    local sdks runtimes major
    sdks=$("$DOTNET_ROOT/dotnet" --list-sdks)
    runtimes=$("$DOTNET_ROOT/dotnet" --list-runtimes)
    printf '%s\n%s\n' "$sdks" "$runtimes"
    for major in 10 11; do
        grep -Eq "^$major[.]" <<< "$sdks"
    done
    for major in 8 9 10 11; do
        grep -Eq "^Microsoft.NETCore.App $major[.]" <<< "$runtimes"
        grep -Eq "^Microsoft.AspNetCore.App $major[.]" <<< "$runtimes"
    done
}
run 'Microsoft SDKs en runtimes controleren' verify_microsoft_dotnet

add_profile_path() {
    local file="$1" dir="$2" entry
    entry="case \":\$PATH:\" in *\":$dir:\"*) ;; *) export PATH=\"$dir:\$PATH\";; esac"
    grep -Fxq "$entry" "$file" 2>/dev/null || printf '\n%s\n' "$entry" >> "$file"
}

# Vervang alleen de oude PATH-regels van dit script. Een login-shell kan beide
# bestanden inlezen, dus controleer ook bij het inlezen of de map al in PATH staat.
for rc in "$HOME/.profile" "$HOME/.bashrc"; do
    if grep -Fxq 'export PATH="$DOTNET_ROOT:$DOTNET_ROOT/tools:$PATH"' "$rc" 2>/dev/null ||
        grep -Fxq 'export PATH="/opt/mssql-tools18/bin:$PATH"' "$rc" 2>/dev/null; then
        sed -i --follow-symlinks \
            -e '/^export PATH="\$DOTNET_ROOT:\$DOTNET_ROOT\/tools:\$PATH"$/d' \
            -e '/^export PATH="\/opt\/mssql-tools18\/bin:\$PATH"$/d' "$rc"
    fi
    line='export DOTNET_ROOT="$HOME/.dotnet"'
    grep -Fxq "$line" "$rc" 2>/dev/null || printf '\n%s\n' "$line" >> "$rc"
    add_profile_path "$rc" '$HOME/.dotnet/tools'
    add_profile_path "$rc" '$DOTNET_ROOT'
done

# =============================================================================
# SQL Server-clienttools (sqlcmd en bcp)
# Officiële Microsoft APT-bron voor Ubuntu 26.04; ODBC 18 i.p.v. Go-releasearchief.
# Geen wijziging aan bestaande SQL Server-databases.
# =============================================================================
if [[ -n "$(apt_version packages-microsoft-prod)" ]]; then
    install_apt packages-microsoft-prod
else
    run 'Microsoft SQL-client pakketbron downloaden' curl -fsSL https://packages.microsoft.com/config/ubuntu/26.04/packages-microsoft-prod.deb -o "$work/packages-microsoft-prod.deb"
    run 'Microsoft SQL-client pakketbron installeren' sudo DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 --no-remove install -y "$work/packages-microsoft-prod.deb"
fi
run 'APT-pakketlijsten SQL-client' sudo apt-get update
run 'sqlcmd en bcp (mssql-tools18)' sudo ACCEPT_EULA=Y DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 --no-remove install -y msodbcsql18 mssql-tools18
export PATH="/opt/mssql-tools18/bin:$PATH"
hash -r
for rc in "$HOME/.profile" "$HOME/.bashrc"; do
    add_profile_path "$rc" /opt/mssql-tools18/bin
done
run 'sqlcmd beschikbaar' test -x /opt/mssql-tools18/bin/sqlcmd

# Controleer uitsluitend NuGet-versiemetadata; installeer alleen een nieuwere stabiele toolversie.
nuget_latest() {
    local package="$1" major="${2:-}"
    curl -fsSL "https://api.nuget.org/v3-flatcontainer/${package,,}/index.json" |
        python3 -c 'import json,re,sys; v=[x for x in json.load(sys.stdin)["versions"] if re.fullmatch(r"[0-9]+(?:\.[0-9]+)+",x) and (not sys.argv[1] or x.split(".")[0]==sys.argv[1])]; print(max(v,key=lambda x:tuple(map(int,x.split(".")))))' "$major"
}
dotnet_global() {
    local package="$1" major="$2" installed latest
    shift 2
    current="$package"
    installed=$(dotnet tool list --global | awk -v p="$package" 'tolower($1)==tolower(p){print $2}')
    latest=$(nuget_latest "$package" "$major")
    if [[ -n "$installed" ]] && dpkg --compare-versions "$installed" ge "$latest"; then
        record "$package" 'Al aanwezig' "$installed"
    else
        dotnet tool update --global "$package" --version "$latest" "$@"
        if [[ -n "$installed" ]]; then record "$package" 'Bijgewerkt' "$latest"
        else record "$package" 'Geinstalleerd' "$latest"; fi
    fi
    current=''
}
dotnet_global dotnet-ef 10
dotnet_global NSwag.ConsoleCore '' --allow-roll-forward

# =============================================================================
# MAUI Android, Android SDK en Microsoft OpenJDK
# Installeert maui-android in beide SDK's, accepteert Android-licenties.
# iOS vereist macOS/Xcode.
# =============================================================================
install_apt android-sdk-platform-tools-common unzip default-jre
android_sdk="$HOME/Android/Sdk"
maui() (
    major="$1"
    sdk=$(dotnet --list-sdks | awk -v major="$major" '$1 ~ ("^" major "[.]") {print $1}' | sort -V | tail -1)
    mkdir -p "$work/maui$major" "$android_sdk" "$HOME/Android/Jdk/net$major"
    cd "$work/maui$major"
    printf '{"sdk":{"version":"%s","rollForward":"disable"}}\n' "$sdk" > global.json
    dotnet workload install maui-android
    # De eerdere Ubuntu-installatie meldde succes ondanks een lege workloadlijst.
    dotnet workload list | tee "$work/maui$major/workloads.txt"
    grep -Eq '^[[:space:]]*maui-android[[:space:]]' "$work/maui$major/workloads.txt"
    dotnet new maui -n AndroidSetup -o setup --no-restore
    dotnet build setup/AndroidSetup.csproj -t:InstallAndroidDependencies -f "net${major}.0-android" \
        "-p:TargetFrameworks=net${major}.0-android" "-p:AndroidSdkDirectory=$android_sdk" \
        "-p:JavaSdkDirectory=$HOME/Android/Jdk/net$major" -p:AcceptAndroidSDKLicenses=True
)
run 'MAUI Android + Android SDK/JDK .NET 10' maui 10
run 'MAUI Android + Android SDK/JDK .NET 11' maui 11

# Standaard Java-home voor .NET 10 LTS; project kan de .NET 11 JDK gebruiken.
current='Java-home voor .NET 10'
javac=$(find "$HOME/Android/Jdk/net10" -maxdepth 4 -type f -path '*/bin/javac' -print -quit)
if [[ ! -x "$javac" ]]; then
    echo 'Geen uitvoerbare javac gevonden in de JDK voor .NET 10.'
    exit 1
fi
current=''
java_home=$(dirname "$(dirname "$javac")")
mkdir -p "$HOME/.config/android-dev"
cat > "$HOME/.config/android-dev/env.sh" <<ENV
export ANDROID_HOME="$android_sdk"
export JAVA_HOME="$java_home"
case ":\$PATH:" in *":\$ANDROID_HOME/platform-tools:"*) ;; *) export PATH="\$ANDROID_HOME/platform-tools:\$PATH";; esac
case ":\$PATH:" in *":\$JAVA_HOME/bin:"*) ;; *) export PATH="\$JAVA_HOME/bin:\$PATH";; esac
ENV

# =============================================================================
# Aspire en Docker
# Vervangt Aspire-workload, Docker Desktop en WSL. Aspire beheert RabbitMQ/Seq.
# =============================================================================
dotnet_global Aspire.Cli ''
current=Aspire.ProjectTemplates
template_version=$(DOTNET_CLI_UI_LANGUAGE=en-US dotnet new uninstall | awk 'tolower($1)=="aspire.projecttemplates"{found=1; next} found && $1=="Version:"{print $2; found=0}')
latest_template=$(nuget_latest Aspire.ProjectTemplates)
if [[ -n "$template_version" ]] && dpkg --compare-versions "$template_version" ge "$latest_template"; then
    record Aspire.ProjectTemplates 'Al aanwezig' "$template_version"
else
    dotnet new install "Aspire.ProjectTemplates@$latest_template"
    if [[ -n "$template_version" ]]; then record Aspire.ProjectTemplates 'Bijgewerkt' "$latest_template"
    else record Aspire.ProjectTemplates 'Geinstalleerd' "$latest_template"; fi
fi
current=''
install_apt docker.io docker-compose-v2
run 'Docker-service' sudo systemctl enable --now docker
run 'Docker-groep' sudo usermod -aG docker "$(id -un)"

# =============================================================================
# SQL Server 2025 Enterprise Developer (native Ubuntu 26.04-preview)
# Vervangt SQL Server 2022 Developer op Windows. Lokale opslag /var/opt/mssql.
# Alleen nieuwe installaties configureren; bestaande databases niet wijzigen.
# Developer Edition is uitsluitend voor ontwikkeling en testen.
# =============================================================================
# Een bestaande server kan de masterdatabase op een andere locatie hebben.
if sudo test -e /var/opt/mssql/data/master.mdf ||
    { sudo test -f /var/opt/mssql/mssql.conf &&
        sudo grep -Eiq '^[[:space:]]*masterdatafile[[:space:]]*=[[:space:]]*[^[:space:]]' /var/opt/mssql/mssql.conf; }; then
    record mssql-server 'Al aanwezig' "$(apt_version mssql-server)"
    record 'SQL Server-configuratie' 'Overgeslagen' 'Bestaande databases behouden'
else
    run 'SQL Server-pakketbron' repo https://packages.microsoft.com/ubuntu/26.04/mssql-server-preview \
        https://packages.microsoft.com/keys/microsoft-2025.asc /usr/share/keyrings/mssql-server-archive-keyring.gpg \
        /etc/apt/sources.list.d/mssql-server-devpc.list \
        'deb [arch=amd64 signed-by=/usr/share/keyrings/mssql-server-archive-keyring.gpg] https://packages.microsoft.com/ubuntu/26.04/mssql-server-preview resolute main'
    run 'APT-pakketlijsten SQL Server' sudo apt-get update
    install_apt mssql-server
    sql_setup() {
        local password="$sql_setup_password"
        if [[ -z "$password" ]]; then
            read -rsp 'SQL Server sa-wachtwoord: ' password
            printf '\n'
        fi
        sudo install -d -o mssql -g mssql -m 0750 /var/opt/mssql/{data,transaction-log,backup}
        sudo /opt/mssql/bin/mssql-conf set filelocation.defaultdatadir /var/opt/mssql/data
        sudo /opt/mssql/bin/mssql-conf set filelocation.defaultlogdir /var/opt/mssql/transaction-log
        sudo /opt/mssql/bin/mssql-conf set filelocation.defaultbackupdir /var/opt/mssql/backup
        sudo /opt/mssql/bin/mssql-conf set network.ipaddress 127.0.0.1
        MSSQL_PID=EnterpriseDeveloper ACCEPT_EULA=Y MSSQL_SA_PASSWORD="$password" \
            sudo --preserve-env=MSSQL_PID,ACCEPT_EULA,MSSQL_SA_PASSWORD /opt/mssql/bin/mssql-conf -n setup
        sudo systemctl enable --now mssql-server
    }
    run 'SQL Server-configuratie' sql_setup
fi
unset sql_setup_password

# =============================================================================
# SQL-beheer
# Vervangt SSMS/Azure Data Studio (VS Code MSSQL, DBeaver), sqlcmd en SqlPackage.
# =============================================================================
run 'DBeaver-pakketbron' repo https://dbeaver.io/debs/dbeaver-ce \
    https://dbeaver.io/debs/dbeaver.gpg.key /usr/share/keyrings/dbeaver.gpg \
    /etc/apt/sources.list.d/dbeaver.list \
    'deb [signed-by=/usr/share/keyrings/dbeaver.gpg] https://dbeaver.io/debs/dbeaver-ce /'
run 'APT-pakketlijsten DBeaver' sudo apt-get update
install_apt dbeaver-ce
dotnet_global Microsoft.SqlPackage ''

# =============================================================================
# PATH voor nieuwe terminalsessies
# =============================================================================
for rc in "$HOME/.profile" "$HOME/.bashrc"; do
    add_profile_path "$rc" '$HOME/.local/bin'
    line='[ ! -r "$HOME/.config/android-dev/env.sh" ] || . "$HOME/.config/android-dev/env.sh"'
    grep -Fxq "$line" "$rc" 2>/dev/null || printf '\n%s\n' "$line" >> "$rc"
done
echo 'Klaar. Log uit en opnieuw in voor Docker-groep en eventuele fontwijzigingen.'
