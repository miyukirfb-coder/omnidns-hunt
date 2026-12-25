#!/usr/bin/env bash
set -e

INSTALL_DIR="$HOME/.hunt"
BIN_PATH="/usr/local/bin/hunt"

echo "[*] Initializing OMNIDNS HUNT installer..."

if command -v apt-get >/dev/null 2>&1; then
    echo "[*] Installing system dependencies (python3-venv, python3-pip)..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq python3-venv python3-pip
fi

mkdir -p "$INSTALL_DIR"
cat << 'PYEOF' > "$INSTALL_DIR/hunt.py"
import sys
import json
import urllib.request
import urllib.parse
import concurrent.futures
import dns.resolver
from rich.console import Console
from rich.table import Table
from rich.panel import Panel

console = Console()

COMMON_MODIFIERS = [
    "", "-dev", "-staging", "-uat", "-test", "-prod",
    "-api", "-internal", "-vpn", "-portal", "-app", "-web",
    "1", "2", "01", "02"
]

def search_crtsh_global(prefix, domain=None):
    if domain:
        query = f"%{prefix}%.{domain}"
    else:
        query = f"%{prefix}%.%"
    url = f"https://crt.sh/?q={urllib.parse.quote(query)}&output=json"
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) OMNIDNS-HUNT/1.0"}
    )
    results = set()
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            for entry in data:
                for name in entry.get("name_value", "").split("\n"):
                    name = name.strip().lower()
                    if name.startswith("*."):
                        name = name[2:]
                    if not name:
                        continue
                    if prefix.lower() in name:
                        if domain and not name.endswith(domain.lower()):
                            continue
                        results.add(name)
    except Exception as e:
        return [], str(e)
    return sorted(results), None

def resolve_a(hostname):
    resolver = dns.resolver.Resolver()
    resolver.timeout = 3
    resolver.lifetime = 3
    try:
        answers = resolver.resolve(hostname, "A")
        ips = [r.to_text() for r in answers]
        return hostname, ips
    except Exception:
        return hostname, []

def active_prefix_probe(prefix, domain):
    candidates = set()
    p = prefix.strip().lower()
    d = domain.strip().lower()
    for mod in COMMON_MODIFIERS:
        candidates.add(f"{p}{mod}.{d}")
        if mod:
            clean_mod = mod.lstrip("-")
            candidates.add(f"{clean_mod}-{p}.{d}")
            candidates.add(f"{clean_mod}.{p}.{d}")

    found = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=15) as ex:
        futures = [ex.submit(resolve_a, host) for host in candidates]
        for fut in concurrent.futures.as_completed(futures):
            host, ips = fut.result()
            if ips:
                found[host] = ips
    return found

def main():
    if len(sys.argv) < 2:
        console.print("[bold yellow]Usage:[/bold yellow]")
        console.print("  Global CT search : hunt <prefix>")
        console.print("  Domain-scoped    : hunt <prefix> <domain>")
        console.print("\n[bold cyan]Examples:[/bold cyan]")
        console.print("  hunt corebanking")
        console.print("  hunt corebanking mandiri.co.id")
        sys.exit(1)

    prefix = sys.argv[1].strip().lower()
    domain = sys.argv[2].strip().lower() if len(sys.argv) > 2 else None

    scope_text = f"Target Domain: [bold]{domain}[/bold]" if domain else "Scope: [bold]Global Certificate Transparency (Internet-wide)[/bold]"
    console.print(Panel(
        f"[bold cyan]OMNIDNS :: PREFIX HUNTER[/bold cyan]\nPrefix/Keyword: [bold green]{prefix}[/bold green]\n{scope_text}",
        expand=False
    ))

    active_hits = {}
    if domain:
        with console.status(f"[bold green]Probing active DNS permutations for '{prefix}' on {domain}...[/bold green]", spinner="dots"):
            active_hits = active_prefix_probe(prefix, domain)

    with console.status(f"[bold green]Searching Certificate Transparency logs for '{prefix}'...[/bold green]", spinner="dots"):
        ct_hits, ct_err = search_crtsh_global(prefix, domain)

    if ct_err:
        console.print(f"[dim]CT log note (crt.sh): {ct_err}[/dim]")

    # Merge results
    all_hosts = sorted(set(ct_hits) | set(active_hits.keys()))

    if not all_hosts:
        console.print(f"[yellow]No matching subdomains found for prefix '{prefix}'.[/yellow]")
        return

    # Batasi output agar rapi di terminal jika global search sangat besar
    display_hosts = all_hosts[:100]

    table = Table(show_header=True, header_style="bold magenta", expand=True)
    table.add_column("#", style="dim", width=5, justify="right")
    table.add_column("Matched Hostname", style="cyan", overflow="fold")
    table.add_column("Source", style="yellow", no_wrap=True)
    if domain:
        table.add_column("Resolved IP", style="green", overflow="fold")

    for i, host in enumerate(display_hosts, 1):
        sources = []
        if host in active_hits:
            sources.append("DNS Active")
        if host in ct_hits:
            sources.append("CT Log")
        src_str = " + ".join(sources)

        if domain:
            ip_str = ", ".join(active_hits.get(host, ["-"]))
            table.add_row(str(i), host, src_str, ip_str)
        else:
            table.add_row(str(i), host, src_str)

    console.print(table)
    console.print(f"[bold green]Total discovered:[/bold green] {len(all_hosts)} hostnames" + (" (showing first 100)" if len(all_hosts) > 100 else ""))

if __name__ == "__main__":
    main()
PYEOF

echo "[*] Setting up isolated Python environment..."
python3 -m venv "$INSTALL_DIR/venv"
"$INSTALL_DIR/venv/bin/pip" install --quiet --upgrade pip
"$INSTALL_DIR/venv/bin/pip" install --quiet dnspython rich

echo "[*] Registering global command 'hunt'..."
sudo tee "$BIN_PATH" > /dev/null << BINEOF
#!/usr/bin/env bash
exec "$INSTALL_DIR/venv/bin/python" "$INSTALL_DIR/hunt.py" "\$@"
BINEOF
sudo chmod +x "$BIN_PATH"

echo ""
echo "[+] OMNIDNS HUNT installed successfully!"
echo "    Run: hunt corebanking"
echo "    Run: hunt corebanking mandiri.co.id"
